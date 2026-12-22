import Foundation

typealias LSPObject = [String: Any]

private extension LSPRange {
    var json: LSPObject {
        ["start": ["line": line, "character": column], "end": ["line": endLine, "character": endColumn]]
    }

    init?(_ value: Any?) {
        guard let object = value as? LSPObject,
              let start = object["start"] as? LSPObject, let end = object["end"] as? LSPObject,
              let line = start["line"] as? Int, let column = start["character"] as? Int,
              let endLine = end["line"] as? Int, let endColumn = end["character"] as? Int,
              min(line, column, endLine, endColumn) >= 0, (line, column) <= (endLine, endColumn) else { return nil }
        self.init(line: line, column: column, endLine: endLine, endColumn: endColumn)
    }
}

/// All mutable protocol state is confined to one serial queue. Only decoded
/// diagnostics, completions and short status messages cross to the main thread.
final class LanguageSession {
    private struct Document {
        var version: Int
        var edits: [LSPObject] = []
    }

    private let queue = DispatchQueue(label: "com.tactixengineering.forge.LanguageSession", qos: .userInitiated)
    private let root: URL
    private let kind: ServerKind
    private let diagnostics: @MainActor (URL, [LSPDiagnostic]) -> Void
    private let status: @MainActor (String) -> Void
    private let transport = LanguageTransport()
    private var documents: [URL: Document] = [:]
    private var version = 0
    private var requestID = 0
    private var replies: [Int: (Any?) -> Void] = [:]
    private var pendingCompletion: [URL: Int] = [:]
    private var initializing: [LSPObject]? = []
    private var stopped = false
    private var folders: [LSPObject] { [["uri": root.absoluteString, "name": root.lastPathComponent]] }

    init(root: URL, kind: ServerKind, diagnostics: @escaping @MainActor (URL, [LSPDiagnostic]) -> Void,
         status: @escaping @MainActor (String) -> Void) {
        self.root = root
        self.kind = kind
        self.diagnostics = diagnostics
        self.status = status
        queue.async { self.start() }
    }

    private func start() {
        do {
            try transport.start(kind, root: root, queue: queue) { [weak self] message in
                guard let self else { return }
                if let message { self.receive(message) }
                else { self.fail() }
            }
        } catch {
            fail()
            return
        }
        var params: LSPObject = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "clientInfo": ["name": ProductIdentity.name],
            "rootUri": root.absoluteString, "workspaceFolders": folders,
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "publishDiagnostics": ["versionSupport": true],
                    "completion": ["completionItem": ["snippetSupport": false]]
                ] as LSPObject
            ] as LSPObject
        ]
        if kind == .rust {
            // A folder opened for reading need not run its build scripts or macros.
            params["initializationOptions"] = [
                "cargo": ["buildScripts": ["enable": false]],
                "procMacro": ["enable": false], "checkOnSave": false
            ] as LSPObject
        }
        request("initialize", params) { [weak self] result in
            guard let self, !self.stopped else { return }
            guard result != nil else { self.fail(); return }
            let pending = self.initializing ?? []
            self.initializing = nil
            self.notify("initialized", [:])
            for message in pending { self.send(message) }
        }
    }

    func open(_ url: URL, text: String) {
        queue.async {
            guard !self.stopped, self.documents[url] == nil else { return }
            self.version += 1
            self.documents[url] = Document(version: self.version)
            self.notify("textDocument/didOpen", ["textDocument": [
                "uri": url.absoluteString, "languageId": self.kind.rawValue, "version": self.version, "text": text
            ] as LSPObject])
        }
    }

    func change(_ url: URL, range: LSPRange?, text: String) {
        change(url, changes: [(range, text)])
    }

    func change(_ url: URL, changes: [(LSPRange?, String)]) {
        queue.async {
            guard self.documents[url] != nil else { return }
            self.cancelCompletion(url)
            let needsFlush = self.documents[url]?.edits.isEmpty == true
            // A batch runs in one queue turn so a timer cannot flush it halfway.
            for (range, text) in changes {
                var edit: LSPObject = ["text": text]
                if let range { edit["range"] = range.json }
                else { self.documents[url]?.edits.removeAll() }
                self.documents[url]?.edits.append(edit)
            }
            if needsFlush {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(90)) { self.flush(url) }
            }
        }
    }

    private func flush(_ url: URL) {
        guard let doc = documents[url], !doc.edits.isEmpty else { return }
        version += 1
        documents[url] = Document(version: version)
        notify("textDocument/didChange", [
            "textDocument": ["uri": url.absoluteString, "version": version] as LSPObject, "contentChanges": doc.edits
        ])
    }

    func save(_ url: URL) {
        queue.async {
            guard self.documents[url] != nil else { return }
            self.flush(url)
            self.notify("textDocument/didSave", ["textDocument": ["uri": url.absoluteString]])
        }
    }

    func close(_ url: URL) {
        queue.async {
            guard self.documents.removeValue(forKey: url) != nil else { return }
            self.cancelCompletion(url)
            self.notify("textDocument/didClose", ["textDocument": ["uri": url.absoluteString]])
        }
    }

    private func cancelCompletion(_ url: URL) {
        guard let id = pendingCompletion.removeValue(forKey: url) else { return }
        notify("$/cancelRequest", ["id": id])
        replies.removeValue(forKey: id)?(nil)
    }

    func complete(_ url: URL, line: Int, column: Int, completion: @escaping ([LSPCompletion]) -> Void) {
        queue.async { [self] in
            self.cancelCompletion(url)
            self.flush(url)
            guard let version = self.documents[url]?.version else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            self.pendingCompletion[url] = self.request("textDocument/completion", [
                "textDocument": ["uri": url.absoluteString], "position": ["line": line, "character": column]
            ]) { [weak self] response in
                self?.pendingCompletion[url] = nil
                let doc = self?.documents[url]
                let current = doc?.version == version && doc?.edits.isEmpty == true
                let items = current ? Self.completions(response) : []
                DispatchQueue.main.async { completion(items) }
            }
        }
    }

    private static func completions(_ result: Any?) -> [LSPCompletion] {
        let objects = result as? [LSPObject] ?? (result as? LSPObject)?["items"] as? [LSPObject] ?? []
        return objects.compactMap { item in
            guard let label = item["label"] as? String, item["insertTextFormat"] as? Int != 2 else { return nil }
            let edit = item["textEdit"] as? LSPObject
            let text = edit?["newText"] as? String ?? item["insertText"] as? String ?? label
            let range = LSPRange(edit?["range"] ?? edit?["replace"])
            return LSPCompletion(label: label, detail: item["detail"] as? String ?? "", insertText: text, edit: range)
        }
    }

    private func publish(_ params: LSPObject) {
        guard let uri = params["uri"] as? String, let url = URL(string: uri),
              let doc = documents[url], doc.edits.isEmpty,
              (params["version"] as? Int ?? doc.version) == doc.version,
              let reports = params["diagnostics"] as? [LSPObject] else { return }
        let results = reports.compactMap { item -> LSPDiagnostic? in
            guard let range = LSPRange(item["range"]), let message = item["message"] as? String else { return nil }
            return LSPDiagnostic(line: range.line, column: range.column,
                                 endLine: range.endLine, endColumn: range.endColumn,
                                 severity: item["severity"] as? Int ?? 1, message: message)
        }
        DispatchQueue.main.async { [diagnostics] in diagnostics(url, results) }
    }

    private func receive(_ message: LSPObject) {
        guard let method = message["method"] as? String else {
            if let id = message["id"] as? Int { replies.removeValue(forKey: id)?(message["result"]) }
            return
        }
        guard !stopped else { return }
        let params = message["params"] as? LSPObject ?? [:]
        if method == "textDocument/publishDiagnostics" { publish(params) }
        guard let id = message["id"] else { return }
        var response: LSPObject = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "workspace/workspaceFolders": response["result"] = folders
        case "workspace/configuration":
            response["result"] = Array(repeating: NSNull(), count: (params["items"] as? [Any])?.count ?? 0)
        case "window/showMessageRequest", "workspace/diagnostic/refresh", "client/registerCapability",
             "client/unregisterCapability", "window/workDoneProgress/create":
            response["result"] = NSNull()
        default: response["error"] = ["code": -32601, "message": "Unsupported method"] as LSPObject
        }
        send(response)
    }

    private func notify(_ method: String, _ params: LSPObject) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    @discardableResult
    private func request(_ method: String, _ params: LSPObject, reply: @escaping (Any?) -> Void) -> Int {
        requestID += 1
        let id = requestID
        replies[id] = reply
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.replies.removeValue(forKey: id)?(nil)
        }
        return id
    }

    private func send(_ message: LSPObject) {
        if initializing != nil, let method = message["method"] as? String, method != "initialize" {
            initializing?.append(message)
        } else {
            transport.send(message)
        }
    }

    private func fail() {
        guard !stopped else { return }
        stop()
        transport.terminate()
        DispatchQueue.main.async { [kind, status] in status("\(kind.name) unavailable. \(kind.help)") }
    }

    private func stop() {
        stopped = true
        documents.removeAll()
        initializing = nil
        let callbacks = replies.values
        replies.removeAll()
        for reply in callbacks { reply(nil) }
    }

    func shutdown() {
        queue.async { [self] in
            guard !self.stopped else { return }
            let ready = self.initializing == nil
            self.stop()
            guard ready else { self.transport.terminate(); return }
            self.request("shutdown", [:]) { [weak self] _ in
                self?.notify("exit", [:])
            }
            // Keep the session alive for the shutdown response, with a bounded
            // fallback for a server that stopped servicing requests.
            self.queue.asyncAfter(deadline: .now() + 2) { self.transport.terminate() }
        }
    }
}
