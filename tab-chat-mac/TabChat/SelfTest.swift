import AppKit
import WebKit

/// `TABCHAT_SELFTEST=1 TabChat.app/Contents/MacOS/TabChat` loads the panel, checks the bridge and
/// that both APIs are reachable from the page (CORS), prints JSON and quits. Doesn't touch a saved API key.
enum SelfTest {
    static let enabled = ProcessInfo.processInfo.environment["TABCHAT_SELFTEST"] == "1"

    static let errorCatcher = """
    window.__errors = [];
    addEventListener('error', (e) => __errors.push(String(e.message)));
    addEventListener('unhandledrejection', (e) => __errors.push(String(e.reason)));
    """

    private static let script = """
    const out = {};
    out.ui = Boolean(document.querySelector('#q') && document.querySelector('.chips') && getComputedStyle(document.body).fontFamily);
    await chrome.storage.local.set({ selftest: true, selftestText: 'x' });
    out.storageGet = await chrome.storage.local.get(['selftest', 'selftestText', 'missing']);
    await chrome.storage.local.remove(['selftest', 'selftestText']);
    out.storageRemoved = await chrome.storage.local.get(['selftest', 'selftestText']);
    await navigator.clipboard.writeText('tabchat-selftest');
    const call = async (url, headers) => {
      try { const r = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: '{}' }); return r.status; }
      catch (e) { return `ERR ${e.message}`; }
    };
    out.anthropic = await call('https://api.anthropic.com/v1/messages',
      { 'x-api-key': 'sk-ant-selftest', 'anthropic-version': '2023-06-01', 'anthropic-dangerous-direct-browser-access': 'true' });
    out.openrouter = await call('https://openrouter.ai/api/v1/chat/completions', { authorization: 'Bearer sk-or-selftest' });
    out.offscreenCanvas = typeof OffscreenCanvas === 'function' && typeof createImageBitmap === 'function';
    out.cleanText = cleanText('Time remaining: 0 h : 12 m : 30 s\\nWhat is 2 + 2?\\n12\\nQuiz 3: Fractions\\n1h 2m 3s',
      'Quiz 3: Fractions — Google Chrome') === 'What is 2 + 2?\\n12' ? 'ok' : 'fail';
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    out.tab = tab ? { title: tab.title, active: tab.active, idIsNumber: typeof tab.id === 'number' } : null;
    // Real read of the app that was in front when the test started. Without Accessibility permission this
    // must come back as a clear error, not a crash.
    try { const [r] = await chrome.scripting.executeScript({ target: { tabId: tab?.id }, func: visibleText }); out.read = `ok, ${r.result.length} chars`; }
    catch (e) { out.read = `error: ${e.message}`; }
    out.otherScript = await chrome.scripting.executeScript({ func: () => 1 }).then(() => 'resolved', (e) => `rejected: ${e.message}`);
    // Crop path used after ⌥⇧S: a 400×200 "Retina" capture, a 100×50 pt box on a 200 pt wide screen → 200×100 px.
    const c = new OffscreenCanvas(400, 200);
    c.getContext('2d').fillRect(0, 0, 400, 200);
    const fr = new FileReader();
    const shotUrl = await new Promise(async (ok) => { fr.onload = () => ok(fr.result); fr.readAsDataURL(await c.convertToBlob({ type: 'image/jpeg' })); });
    const cropped = await toJpeg(await (await fetch(shotUrl)).blob(), { rect: { x: 10, y: 10, w: 100, h: 50 }, vw: 200 });
    const bmp = await createImageBitmap(await (await fetch(`data:image/jpeg;base64,${cropped}`)).blob());
    out.crop = `${bmp.width}x${bmp.height}`;
    // Without Screen Recording permission both must fail with a clear message.
    out.capture = await chrome.tabs.captureVisibleTab().then((u) => `ok, ${u.slice(0, 23)}`, (e) => `error: ${e.message}`);
    // Settings → Hide from screen sharing: the switch exists and saves; Swift checks the window after.
    const hide = document.getElementById('hideShare');
    out.hideSwitch = Boolean(hide);
    if (hide) { hide.checked = true; hide.dispatchEvent(new Event('change')); await new Promise((r) => setTimeout(r, 300)); }
    out.jsErrors = window.__errors;
    return JSON.stringify(out);
    """

    /// Line joining in ScreenReader: pieces on one visual line join, a repeated label is dropped once.
    private static func checkLines() -> String {
        let r = { (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) in CGRect(x: x, y: y, width: w, height: h) }
        let items: [ScreenReader.Item] = [
            .init(text: "What is", rect: r(10, 100, 50, 20)), .init(text: "2 + 2", rect: r(62, 100, 40, 20)),
            .init(text: "?", rect: r(104, 100, 8, 20)),
            .init(text: "A. 4", rect: r(10, 140, 40, 20)),
            .init(text: "Submit", rect: r(10, 180, 60, 30)), .init(text: "Submit", rect: r(14, 185, 50, 20)),
            .init(text: "x = 11", rect: r(10, 220, 50, 20)), .init(text: "1", rect: r(62, 220, 10, 20)),
            .init(text: "no frame", rect: nil),
        ]
        let flipped = Capture.topLeft(CGRect(x: 10, y: 700, width: 100, height: 50), height: 1000)
        guard flipped == CGRect(x: 10, y: 250, width: 100, height: 50) else { return "fail: topLeft \(flipped)" }
        let got = ScreenReader.lines(items)
        let want = "What is 2 + 2 ?\nA. 4\nSubmit\nx = 11 1\nno frame"
        return got == want ? "ok" : "fail: \(got.debugDescription)"
    }

    /// Keychain round trip on its own entry: never reads the saved API key, so no password prompt after a rebuild.
    private static func checkKeychain() -> String {
        do {
            try Keychain.write("sk-or-selftest", account: "selftest")
            let a = Keychain.read(account: "selftest")
            try Keychain.write("", account: "selftest")
            let b = Keychain.read(account: "selftest")
            return a == "sk-or-selftest" && b == nil ? "ok" : "fail: \(a ?? "nil") / \(b ?? "nil")"
        } catch { return "fail: \(error.localizedDescription)" }
    }

    static func run(in webView: WKWebView) {
        print("{\"swiftLines\":\"\(checkLines())\",\"hotkey\":\(Hotkey.registered),\"keychain\":\"\(checkKeychain())\"}")
        let saved = NSPasteboard.general.string(forType: .string)
        let hideKey = "storage.hideFromSharing", savedHide = UserDefaults.standard.object(forKey: hideKey)
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            print("{\"hiddenFromSharing\":\(webView.window?.sharingType == NSWindow.SharingType.none)}")
            UserDefaults.standard.set(savedHide, forKey: hideKey) // put your own setting back
            let clipboard = NSPasteboard.general.string(forType: .string)
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
            switch result {
            case .success(let json): print(json, "\n{\"clipboard\":\"\(clipboard ?? "nil")\"}")
            case .failure(let error): print("SELFTEST FAILED:", error)
            }
            exit(0)
        }
    }
}
