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

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let msg = message.body as? [String: Any], let op = msg["op"] as? String else {
            replyHandler(nil, "Bad message")
            return
        }
        switch op {
        case "storage.get":
            replyHandler(Storage.get(msg["keys"] as? [String] ?? []), nil)
        case "storage.set":
            do { try Storage.set(msg["items"] as? [String: Any] ?? [:]); replyHandler(nil, nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        case "storage.remove":
            do { try Storage.remove(msg["keys"] as? [String] ?? []); replyHandler(nil, nil) }
            catch { replyHandler(nil, error.localizedDescription) }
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
    private static let secret = "apiKey"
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
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.bundleIdentifier ?? "dev.keder.tabchat",
        kSecAttrAccount as String: "apiKey",
    ]

    static func read() -> String? {
        var q = query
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
    static func write(_ value: String) throws {
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failed(status: deleted) }
        guard !value.isEmpty else { return }
        var q = query
        q[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failed(status: status) }
    }
}
