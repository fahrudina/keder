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
    const { apiKey } = await chrome.storage.local.get('apiKey');
    if (apiKey) out.keychain = 'skipped: a real key is saved';
    else {
      await chrome.storage.local.set({ apiKey: 'sk-or-selftest' });
      const a = (await chrome.storage.local.get('apiKey')).apiKey;
      await chrome.storage.local.remove('apiKey');
      const b = (await chrome.storage.local.get('apiKey')).apiKey;
      out.keychain = a === 'sk-or-selftest' && b === undefined ? 'ok' : `fail: ${a} / ${b}`;
    }
    await navigator.clipboard.writeText('tabchat-selftest');
    const call = async (url, headers) => {
      try { const r = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: '{}' }); return r.status; }
      catch (e) { return `ERR ${e.message}`; }
    };
    out.anthropic = await call('https://api.anthropic.com/v1/messages',
      { 'x-api-key': 'sk-ant-selftest', 'anthropic-version': '2023-06-01', 'anthropic-dangerous-direct-browser-access': 'true' });
    out.openrouter = await call('https://openrouter.ai/api/v1/chat/completions', { authorization: 'Bearer sk-or-selftest' });
    out.offscreenCanvas = typeof OffscreenCanvas === 'function' && typeof createImageBitmap === 'function';
    out.jsErrors = window.__errors;
    return JSON.stringify(out);
    """

    static func run(in webView: WKWebView) {
        let saved = NSPasteboard.general.string(forType: .string)
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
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
