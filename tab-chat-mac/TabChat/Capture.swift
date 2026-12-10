import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// Global ⌥⇧S. Carbon hot keys need no permission and work while another app is active.
enum Hotkey {
    private static var handler: () -> Void = {}
    private static var ref: EventHotKeyRef?
    private(set) static var registered = false

    /// Returns false when another app already owns ⌥⇧S.
    @discardableResult
    static func register(_ onPress: @escaping () -> Void) -> Bool {
        handler = onPress
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in Hotkey.handler(); return noErr }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x5443_4854), id: 1) // "TCHT"
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(optionKey | shiftKey), id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("TabChat: couldn't register ⌥⇧S (\(status)); another app may use it.") }
        registered = status == noErr
        return registered
    }
}

/// Screenshots for chrome.tabs.captureVisibleTab and the ⌥⇧S region select (selectRegion in panel.js).
enum Capture {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Set by a drag in selectRegion: the next capture is of this display (the rect is cropped in panel.js).
    /// nil: the next capture is the target app's front window.
    private static var pendingDisplay: CGDirectDisplayID?
    private static var overlay: RegionOverlay?
    private static var askedPermission = false

    static func checkPermission() throws {
        if CGPreflightScreenCaptureAccess() { return }
        if !askedPermission { askedPermission = true; CGRequestScreenCaptureAccess() } // system prompt, once per launch
        throw Failure("Tab Chat needs Screen Recording permission for screenshots. Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording, then try again.")
    }

    // MARK: Region select

    /// Dims the screen under the mouse and lets you drag a box. Calls back with what panel.js selectRegion() returns:
    /// { rect: {x, y, w, h} in points from the top left, vw: screen width in points }, { rect: null } for a click
    /// (whole window), or nil for Esc.
    static func selectRegion(_ done: @escaping ([String: Any]?) -> Void) throws {
        try checkPermission()
        guard overlay == nil else { return done(nil) } // already selecting
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        pendingDisplay = nil
        overlay = RegionOverlay(screen: screen) { rect in
            overlay = nil
            guard let rect else { return done(nil) }
            guard rect.width >= 8, rect.height >= 8 else { return done(["rect": NSNull()]) }
            pendingDisplay = screen.displayID
            let r = topLeft(rect, height: screen.frame.height)
            done(["rect": ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height], "vw": screen.frame.width])
        }
    }

    /// AppKit view coordinates (origin bottom left) → top left, like CSS.
    static func topLeft(_ r: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }

    // MARK: Capture

    /// JPEG data URL, like captureVisibleTab({ format: 'jpeg', quality: 90 }). Tab Chat's own windows are never in it.
    static func capture(target: NSRunningApplication?, _ done: @escaping (Result<String, Error>) -> Void) {
        let display = pendingDisplay
        pendingDisplay = nil
        Task {
            do {
                try checkPermission()
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let filter: SCContentFilter
                let window = target.flatMap { frontWindowID(of: $0.processIdentifier) }.flatMap { id in content.windows.first { $0.windowID == id } }
                if display == nil, let window {
                    filter = SCContentFilter(desktopIndependentWindow: window)
                } else {
                    // A drag, or an app without a normal window (a dialog, a menu bar app): the whole screen.
                    let id = display ?? (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.displayID
                    guard let scDisplay = content.displays.first(where: { $0.displayID == id }) else { throw Failure("The screen is no longer connected.") }
                    let me = content.applications.filter { $0.processID == getpid() }
                    filter = SCContentFilter(display: scDisplay, excludingApplications: me, exceptingWindows: [])
                }
                let info = SCShareableContent.info(for: filter)
                let config = SCStreamConfiguration()
                config.width = Int(info.contentRect.width * CGFloat(info.pointPixelScale))
                config.height = Int(info.contentRect.height * CGFloat(info.pointPixelScale))
                config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                else { throw Failure("Couldn't encode the screenshot.") }
                let url = "data:image/jpeg;base64," + jpeg.base64EncodedString()
                await MainActor.run { done(.success(url)) }
            } catch {
                await MainActor.run { done(.failure(error)) }
            }
        }
    }

    /// Front-most normal window of the app. CGWindowList is ordered front to back.
    private static func frontWindowID(of pid: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let window = list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        return (window?[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

/// Full-screen see-through window for the drag box. Same look as selectRegion() in panel.js:
/// 25% black, orange box, dark tip at the top, crosshair. It's above every window, Tab Chat's panel too.
final class RegionOverlay: NSPanel {
    private let done: (CGRect?) -> Void
    private var finished = false

    init(screen: NSScreen, done: @escaping (CGRect?) -> Void) {
        self.done = done
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = SelectView { [weak self] rect in self?.finish(rect) }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(contentView)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) { finish(nil) } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { finish(nil) }

    private func finish(_ rect: CGRect?) {
        guard !finished else { return }
        finished = true
        orderOut(nil)
        done(rect)
    }
}

private final class SelectView: NSView {
    private let onDone: (CGRect?) -> Void
    private var start: NSPoint?
    private var box: CGRect?

    init(onDone: @escaping (CGRect?) -> Void) {
        self.onDone = onDone
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: "Drag to capture · Click for the whole window · Esc to cancel")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .white
        let tip = NSView() // padding 6 × 12, radius 8, #2b2d31
        tip.wantsLayer = true
        tip.layer?.backgroundColor = NSColor(srgbRed: 0x2b / 255, green: 0x2d / 255, blue: 0x31 / 255, alpha: 1).cgColor
        tip.layer?.cornerRadius = 8
        for v in [tip, label] { v.translatesAutoresizingMaskIntoConstraints = false }
        tip.addSubview(label)
        addSubview(tip)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: tip.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: tip.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: tip.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: tip.bottomAnchor, constant: -6),
            tip.centerXAnchor.constraint(equalTo: centerXAnchor),
            tip.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12), // below the menu bar and notch
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        box = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { onDone(box ?? .zero) } // .zero: a click

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        guard let box else { return }
        NSColor.white.withAlphaComponent(0.12).setFill()
        box.fill(using: .sourceOver)
        let path = NSBezierPath(rect: box.insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        NSColor(srgbRed: 0xf5 / 255, green: 0x9e / 255, blue: 0x0b / 255, alpha: 1).setStroke() // #f59e0b
        path.stroke()
    }
}
