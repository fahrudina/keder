import AppKit
import WebKit

/// Menu bar icon + one floating panel that hosts the shared panel.html.
@main
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private var panel: ChatPanel!
    private var statusItem: NSStatusItem!
    private var lastTab: [String: Any] = [:]

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        NSApp.mainMenu = Self.makeMainMenu()  // never shown, but gives ⌘C/⌘V/⌘A/⌘Z/⌘Q to the web view

        panel = ChatPanel(webView: makeWebView())
        panel.onClose = { [weak self] in self?.hidePanel() }
        applyHideFromSharing()
        // The Settings switch (chrome-shim.js) saves to UserDefaults; apply it right away.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyHideFromSharing()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "bubble.left.and.text.bubble.right", accessibilityDescription: "Tab Chat")
            if button.image == nil { button.title = "💬" }
            button.toolTip = "Open Tab Chat"
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        ScreenReader.onTargetChange = { [weak self] in self?.sendTab("activated") }
        ScreenReader.startTracking()
        // ponytail: polls the window title once a second while the panel is open; an AXObserver per app if this ever costs too much.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            if self?.panel.isVisible == true { self?.sendTab("updated") }
        }
        Hotkey.register { [weak self] in self?.captureShortcut() }
        showPanel()
    }

    /// ⌥⇧S: like sw.js, send { type: 'capture', tabId } to the panel. panel.js captureFor() does the rest:
    /// region select, screenshot, then a fresh chat that sends right away. Opens the panel first if it's closed.
    private func captureShortcut() {
        guard let app = ScreenReader.target else { return }
        if !panel.isVisible { showPanel() }
        let send: () -> Void = { [weak self] in
            self?.panel.webView.evaluateJavaScript("window.__tabChatEvent?.('message', { type: 'capture', tabId: \(app.processIdentifier) })")
        }
        // Just closed (×) = reloading: wait for panel.js to add its listener.
        if panel.webView.isLoading { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: send) } else { send() }
    }

    /// Tells panel.js (chrome.tabs.onActivated / onUpdated) about the target app. "updated" only fires when the title changed.
    private func sendTab(_ event: String) {
        guard let app = ScreenReader.target else { return }
        Bridge.axQueue.async {
            let tab = Bridge.tab(for: app)
            DispatchQueue.main.async { [weak self] in
                guard let self, event == "activated" || (tab["title"] as? String) != (self.lastTab["title"] as? String) else { return }
                self.lastTab = tab
                guard let json = try? JSONSerialization.data(withJSONObject: tab), let arg = String(data: json, encoding: .utf8) else { return }
                self.panel.webView.evaluateJavaScript("window.__tabChatEvent?.('\(event)', \(arg))")
            }
        }
    }

    // Left click toggles the panel, like the extension's toolbar icon. Right click shows Quit.
    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            menu.addItem(withTitle: "Quit Tab Chat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil // so the next left click toggles again
            return
        }
        panel.isVisible ? hidePanel() : showPanel()
    }

    /// Privacy in screen shares: ask macOS to leave the panel out of screenshots and recordings.
    /// ponytail: macOS 15+ ScreenCaptureKit apps may ignore sharingType; nothing stronger exists in public API.
    private func applyHideFromSharing() {
        let hide = UserDefaults.standard.bool(forKey: "storage.hideFromSharing") // Storage's "storage." prefix
        panel.sharingType = hide ? .none : .readOnly
    }

    /// Opening the app again (Finder, Spotlight, `open`) while it runs shows the panel.
    /// Without this, a second open did nothing, because the app has no Dock icon or window to bring forward.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private func showPanel() {
        panel.placeTopRight()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.webView)
    }

    /// Closing ends the conversation, as closing the extension's floating window does.
    private func hidePanel() {
        panel.orderOut(nil)
        panel.webView.reload()
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(WebFiles(), forURLScheme: WebFiles.scheme)
        let content = config.userContentController
        content.addScriptMessageHandler(Bridge(), contentWorld: .page, name: Bridge.name)
        let shim = try! String(contentsOf: Bundle.main.url(forResource: "chrome-shim", withExtension: "js")!, encoding: .utf8)
        content.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if SelfTest.enabled { content.addUserScript(WKUserScript(source: SelfTest.errorCatcher, injectionTime: .atDocumentStart, forMainFrameOnly: true)) }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        if #available(macOS 13.3, *) { webView.isInspectable = true } // right click → Inspect Element
        webView.load(URLRequest(url: URL(string: "\(WebFiles.scheme)://app/panel.html")!))
        return webView
    }

    // Stay on the panel: a file dropped on the window or any link must not navigate away.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.scheme == WebFiles.scheme ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if SelfTest.enabled { SelfTest.run(in: webView) }
    }

    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Quit Tab Chat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}

/// The floating window: same size, place and title bar as the extension's (sw.js toggleOverlay).
/// Non-activating, so the app you're working in stays the active app while you type here.
final class ChatPanel: NSPanel {
    static let barHeight: CGFloat = 34
    let webView: WKWebView
    var onClose: () -> Void = {}
    private var fullHeight: CGFloat?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 620),
                   styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Tab Chat"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(kind)?.isHidden = true }
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary] // also over full-screen apps
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        minSize = NSSize(width: 280, height: Self.barHeight)

        let bar = TitleBar(onMinimize: { [weak self] in self?.toggleMinimized() },
                           onClose: { [weak self] in self?.onClose() })
        let root = NSView()
        for view in [bar, webView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        contentView = root
    }

    override var canBecomeKey: Bool { true }

    // The app is never active (non-activating panel), so send ⌘ shortcuts to the Edit menu ourselves.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        NSApp.mainMenu?.performKeyEquivalent(with: event) == true || super.performKeyEquivalent(with: event)
    }

    /// Top right of the screen with the mouse, 16 pt from the edges; height min(620, screen - 32).
    func placeTopRight() {
        guard !isVisible, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let height = min(620, area.height - 32)
        fullHeight = nil
        styleMask.insert(.resizable)
        webView.isHidden = false
        setFrame(NSRect(x: area.maxX - 380 - 16, y: area.maxY - 16 - height, width: 380, height: height), display: true)
    }

    /// – button: collapse to the title bar and back. The top edge stays put.
    private func toggleMinimized() {
        var f = frame
        if let h = fullHeight {
            f.origin.y -= h - f.height
            f.size.height = h
            fullHeight = nil
            styleMask.insert(.resizable)
            webView.isHidden = false
        } else {
            fullHeight = f.height
            f.origin.y += f.height - Self.barHeight
            f.size.height = Self.barHeight
            styleMask.remove(.resizable)
            webView.isHidden = true
        }
        setFrame(f, display: true, animate: false)
    }
}

/// Dark bar with "Tab Chat", – and ×. Dragging it moves the window.
final class TitleBar: NSView {
    init(onMinimize: @escaping () -> Void, onClose: @escaping () -> Void) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x2b / 255, green: 0x2d / 255, blue: 0x31 / 255, alpha: 1).cgColor

        let title = NSTextField(labelWithString: "Tab Chat")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = NSColor(srgbRed: 0xf2 / 255, green: 0xf3 / 255, blue: 0xf5 / 255, alpha: 1)
        let minimize = BarButton(symbol: "–", tip: "Minimize", action: onMinimize)
        let close = BarButton(symbol: "×", tip: "Close", action: onClose)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [title, spacer, minimize, close])
        row.spacing = 4
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 6)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

/// 26×26 button, light grey text, white with a faint background on hover.
final class BarButton: NSButton {
    private let run: () -> Void
    private let normal = NSColor(srgbRed: 0xc9 / 255, green: 0xcb / 255, blue: 0xd1 / 255, alpha: 1)

    init(symbol: String, tip: String, action: @escaping () -> Void) {
        run = action
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        toolTip = tip
        setAccessibilityLabel(tip)
        setTitle(symbol, color: normal)
        target = self
        self.action = #selector(clicked)
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setTitle(_ text: String, color: NSColor) {
        attributedTitle = NSAttributedString(string: text, attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 16)])
    }

    @objc private func clicked() { run() }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        setTitle(title, color: .white)
    }
    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
        setTitle(title, color: normal)
    }
}
