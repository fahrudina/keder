import AppKit
import ApplicationServices

/// Reads the visible text of the focused window of the "target" app: the last app you used that isn't Tab Chat.
/// Mac version of visibleText() in panel.js: Accessibility (AX) instead of the DOM.
enum ScreenReader {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// One piece of text and where it is on screen (top-left origin, like AX).
    struct Item {
        let text: String
        let rect: CGRect?
    }

    // MARK: Target app

    private(set) static var target: NSRunningApplication? = pickInitialTarget()
    static var onTargetChange: () -> Void = {}

    private static func pickInitialTarget() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        return front?.processIdentifier == getpid() ? nil : front
    }

    /// Call once at launch.
    static func startTracking() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            target = app
            onTargetChange()
        }
    }

    // MARK: Permission

    private static var asked = false

    /// Shows the system prompt once per launch; after that only reports.
    static func checkPermission() throws {
        if AXIsProcessTrusted() { return }
        if !asked {
            asked = true
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        throw Failure("Tab Chat needs Accessibility permission to read the screen. Turn it on in System Settings → Privacy & Security → Accessibility, then try again.")
    }

    // MARK: Reading

    /// "Window title — App" of the target, for the header (and the title filter). Never sent to the model.
    static func title(of app: NSRunningApplication) -> String {
        let name = app.localizedName ?? "App"
        guard AXIsProcessTrusted(), let window = focusedWindow(of: app),
              let title = string(window, kAXTitleAttribute), !title.isEmpty else { return name }
        return "\(title) — \(name)"
    }

    private static var woken = Set<pid_t>()

    /// Visible text of the target's focused window, one visual line per line. Slow apps time out (1 s per call).
    static func read(_ app: NSRunningApplication) throws -> String {
        try checkPermission()
        let pid = app.processIdentifier
        // Chrome and Electron apps only build the AX tree of web content when asked. Give them a moment the first time.
        if !woken.contains(pid) {
            woken.insert(pid)
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard let window = focusedWindow(of: app) else {
            throw Failure("\(app.localizedName ?? "This app") has no window to read. Click the window you want to ask about, then try again.")
        }
        var items: [Item] = []
        var budget = Budget()
        walk(window, clip: frame(of: window) ?? .infinite, depth: 0, into: &items, budget: &budget)
        return lines(items)
    }

    private static func focusedWindow(of app: NSRunningApplication) -> AXUIElement? {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 1)
        return element(el, kAXFocusedWindowAttribute) ?? element(el, kAXMainWindowAttribute)
    }

    /// Stops huge trees (a long chat history, a big spreadsheet) from taking seconds.
    private struct Budget {
        var nodes = 0
        let deadline = Date().addingTimeInterval(2)
        mutating func spend() -> Bool { nodes += 1; return nodes <= 10_000 && Date() < deadline }
    }

    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
                                     kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray

    /// Depth-first, in AX order (reading order in browsers). `clip` is the part of the screen you can see:
    /// the window, narrowed by every scroll area on the way down, so scrolled-away text is skipped.
    private static func walk(_ el: AXUIElement, clip: CGRect, depth: Int, into items: inout [Item], budget: inout Budget) {
        guard depth < 80, budget.spend() else { return }
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, attributes, AXCopyMultipleAttributeOptions(), &raw) == .success,
              let values = raw as? [AnyObject], values.count == 8 else { return }
        let role = values[0] as? String ?? ""
        let subrole = values[1] as? String ?? ""
        if subrole == "AXApplicationTimer" { return } // ARIA role="timer": a countdown, not content

        var rect: CGRect?
        if let p = point(values[5]), let s = size(values[6]), s.width > 0, s.height > 0 { rect = CGRect(origin: p, size: s) }
        if let r = rect, !r.intersects(clip) { return } // scrolled away or off screen: skip the whole subtree
        let nextClip = role == kAXScrollAreaRole ? rect.map { clip.intersection($0) } ?? clip : clip

        if let text = text(role: role, value: values[2], title: values[3], description: values[4]) {
            items.append(Item(text: text, rect: rect))
        }
        if role == kAXTextFieldRole || role == kAXTextAreaRole { return } // their children repeat the value
        for child in values[7] as? [AXUIElement] ?? [] {
            walk(child, clip: nextClip, depth: depth + 1, into: &items, budget: &budget)
        }
    }

    /// Text a person sees for this element, like visibleText(): page text, typed values, button labels, image descriptions.
    private static func text(role: String, value: AnyObject, title: AnyObject, description: AnyObject) -> String? {
        let clean = { (v: AnyObject) -> String? in
            guard let s = v as? String else { return nil }
            let t = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        switch role {
        case kAXStaticTextRole: return clean(value)
        case kAXTextAreaRole: return clean(value) // documents (TextEdit, Pages, Notes) are text areas
        case kAXTextFieldRole, kAXComboBoxRole: return clean(value).map { "[typed: \($0)]" }
        case kAXButtonRole, kAXRadioButtonRole, kAXCheckBoxRole, kAXPopUpButtonRole, kAXMenuButtonRole:
            return clean(title) ?? clean(description)
        case kAXImageRole: return clean(description).map { "[image: \($0)]" }
        default: return nil
        }
    }

    /// Joins items into visual lines: an item continues the line when its middle is inside the line's
    /// height band and it starts to the right. So "What is " + "2 + 2" + "?" in separate spans is one line,
    /// and the lines the timer filter and auto-answer work on match what you see.
    static func lines(_ items: [Item]) -> String {
        var out: [String] = []
        var band: CGRect?
        var last: String?
        for item in items {
            if item.text == last { continue } // a button's title, then the same text as its own label
            last = item.text
            if let r = item.rect, let b = band, r.midY > b.minY, r.midY < b.maxY, r.minX >= b.minX, !out.isEmpty {
                out[out.count - 1] += " " + item.text
                band = b.union(r)
            } else {
                out.append(item.text)
                band = item.rect
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: AX helpers

    private static func value(_ el: AXUIElement, _ attr: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
    }
    private static func string(_ el: AXUIElement, _ attr: String) -> String? { value(el, attr) as? String }
    private static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = value(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private static func frame(of el: AXUIElement) -> CGRect? {
        guard let p = value(el, kAXPositionAttribute).flatMap(point), let s = value(el, kAXSizeAttribute).flatMap(size) else { return nil }
        return CGRect(origin: p, size: s)
    }
    private static func point(_ v: AnyObject) -> CGPoint? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    private static func size(_ v: AnyObject) -> CGSize? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
}
