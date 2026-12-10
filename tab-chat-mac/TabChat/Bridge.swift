import AppKit
import Security
import WebKit

/// Serves the bundled web files (panel.html/css/js) at tabchat://app/…
/// A real origin instead of file:// so fetch() to the APIs works like in the extension.
final class WebFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "tabchat"
    private let root = Bundle.main.resourceURL!.appendingPathComponent("web")
    private let types = ["html": "text/html", "css": "text/css", "js": "text/javascript"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let file = root.appendingPathComponent(url.path).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/"), // no ../ out of web/
              let data = try? Data(contentsOf: file)
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = types[file.pathExtension] ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Type": "\(type); charset=utf-8"])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Answers the calls made by chrome-shim.js.
final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "tabchat"
    /// AX calls can block up to 1 s on a slow app, so they run here, one at a time, off the main thread.
    static let axQueue = DispatchQueue(label: "tabchat.ax")
    /// Keychain calls can wait on a password prompt (after a rebuild, macOS asks again), so they never run on
    /// the main thread. Other storage calls don't queue behind them.
    static let keychainQueue = DispatchQueue(label: "tabchat.keychain")

    private func storage(keys: [String], reply: @escaping (Any?, String?) -> Void, _ work: @escaping () throws -> Any?) {
        let run = {
            let result = Result { try work() }
            DispatchQueue.main.async {
                switch result {
                case .success(let value): reply(value, nil)
                case .failure(let error): reply(nil, error.localizedDescription)
                }
            }
        }
        if keys.contains(Storage.secret) { Self.keychainQueue.async(execute: run) } else { run() }
    }

    /// The target app as a chrome.tabs Tab, so panel.js needs no changes. id = the app's process id.
    static func tab(for app: NSRunningApplication) -> [String: Any] {
        let pid = Int(app.processIdentifier)
        return ["id": pid, "windowId": pid, "title": ScreenReader.title(of: app), "url": "", "active": true]
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let msg = message.body as? [String: Any], let op = msg["op"] as? String else {
            replyHandler(nil, "Bad message")
            return
        }
        switch op {
        case "storage.get":
            let keys = msg["keys"] as? [String] ?? []
            storage(keys: keys, reply: replyHandler) { Storage.get(keys) }
        case "storage.set":
            let items = msg["items"] as? [String: Any] ?? [:]
            storage(keys: Array(items.keys), reply: replyHandler) { try Storage.set(items); return nil }
        case "storage.remove":
            let keys = msg["keys"] as? [String] ?? []
            storage(keys: keys, reply: replyHandler) { try Storage.remove(keys); return nil }
        case "tabs.current":
            guard let app = ScreenReader.target else { return replyHandler(NSNull(), nil) }
            Self.axQueue.async {
                let tab = Self.tab(for: app)
                DispatchQueue.main.async { replyHandler(tab, nil) }
            }
        case "screen.read":
            guard let app = ScreenReader.target else {
                return replyHandler(nil, "No app to read. Click the window you want to ask about, then try again.")
            }
            Self.axQueue.async {
                let result = Result { try ScreenReader.read(app) }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let text): replyHandler(text, nil)
                    case .failure(let error): replyHandler(nil, error.localizedDescription)
                    }
                }
            }
        case "region.select":
            do { try Capture.selectRegion { replyHandler($0 ?? NSNull(), nil) } }
            catch { replyHandler(nil, error.localizedDescription) }
        case "capture":
            Capture.capture(target: ScreenReader.target) { result in
                switch result {
                case .success(let url): replyHandler(url, nil)
                case .failure(let error): replyHandler(nil, error.localizedDescription)
                }
            }
        case "clipboard.write":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(msg["text"] as? String ?? "", forType: .string)
            replyHandler(nil, nil)
        default:
            replyHandler(nil, "Unknown op \(op)")
        }
    }
}

/// chrome.storage.local: the API key in the Keychain, everything else in UserDefaults.
enum Storage {
    static let secret = "apiKey"
    private static let prefix = "storage."
    private static let defaults = UserDefaults.standard

    static func get(_ keys: [String]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in keys {
            if key == secret { out[key] = Keychain.read() }
            else { out[key] = defaults.object(forKey: prefix + key) }
        }
        return out.compactMapValues { $0 } // missing keys are left out, like Chrome
    }

    static func set(_ items: [String: Any]) throws {
        for (key, value) in items {
            if key == secret { try Keychain.write(value as? String ?? "") }
            else if value is NSNull { defaults.removeObject(forKey: prefix + key) }
            else { defaults.set(value, forKey: prefix + key) }
        }
    }

    static func remove(_ keys: [String]) throws {
        for key in keys {
            if key == secret { try Keychain.write("") } else { defaults.removeObject(forKey: prefix + key) }
        }
    }
}

enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: SelfTest.enabled ? "dev.keder.tabchat.selftest" : "dev.keder.tabchat", // the self-check never sees your key
         kSecAttrAccount as String: account]
    }

    static func read(account: String = Storage.secret) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    struct Failed: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Couldn't save the API key in the Keychain (\(status))." }
    }

    /// Empty string deletes the key.
    static func write(_ value: String, account: String = Storage.secret) throws {
        let deleted = SecItemDelete(query(account) as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failed(status: deleted) }
        guard !value.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failed(status: status) }
    }
}
