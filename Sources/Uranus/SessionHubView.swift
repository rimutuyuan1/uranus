import AppKit
import SwiftUI
import WebKit

enum HubRuntime {
    static var assets: URL {
        #if SWIFT_PACKAGE
        return Bundle.module.resourceURL!.appendingPathComponent("SessionHub")
        #else
        return Bundle.main.resourceURL!.appendingPathComponent("SessionHub")
        #endif
    }

    static let desktop = ["ChatGPT", "Codex"].compactMap { name -> URL? in
        let url = URL(fileURLWithPath: "/Applications").appendingPathComponent(name + ".app")
        guard Bundle(url: url)?.bundleIdentifier == "com.openai.codex" else { return nil }
        return url
    }.first
    static func executable(_ name: String) -> URL? {
        guard let url = desktop?.appendingPathComponent("Contents/Resources/" + name),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }
}

// Both views lease the same serial pipe. No listener, shell expansion or logging
// of chat data. Shutdown drains a pending write before closing the child stdin.
final class HubPipe: @unchecked Sendable {
    @MainActor private static var active: HubPipe?
    @MainActor private var leases = 0

    @MainActor static func acquire() -> HubPipe {
        let pipe = active ?? HubPipe()
        active = pipe
        pipe.leases += 1
        return pipe
    }

    @MainActor func release() {
        leases -= 1
        if leases == 0 {
            Self.active = nil
            close()
        }
    }

    private let queue = DispatchQueue(label: "Uranus.sessionHub")
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var closed = false

    private func start() throws {
        guard let node = HubRuntime.executable("node"),
              let cli = HubRuntime.executable("codex-cli/bin/codex") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = node
        process.currentDirectoryURL = HubRuntime.assets
        process.arguments = ["--no-warnings", HubRuntime.assets.appendingPathComponent("bridge.mjs").path]
        var env = ProcessInfo.processInfo.environment
        for key in ["NODE_OPTIONS", "NODE_PATH", "CODEX_CLI_PATH"] { env.removeValue(forKey: key) }
        env["SESSION_HUB_CODEX"] = cli.path
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        child = process
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    private func stop() {
        try? input?.close()
        try? output?.close()
        if let child, child.isRunning { child.terminate() }
        input = nil
        output = nil
        child = nil
    }

    func close() {
        queue.async {
            self.closed = true
            // EOF lets the bridge flush pending membership changes after the
            // last view closes. A timeout still bounds a stalled worker.
            try? self.input?.close()
            self.input = nil
            if let child = self.child {
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
                    if child.isRunning { child.terminate() }
                }
            }
        }
    }

    // Private to the native draft watcher, never part of the WebKit RPC allowlist.
    @MainActor func promoteNew(_ id: String, opened: Date, chat: SessionHubDock.NewChat) async -> String? {
        let action: [String: Any] = ["id": id, "opened": Int(opened.timeIntervalSince1970),
                                     "language": chat.language, "groupOnly": chat.groupOnly]
        guard let data = try? JSONSerialization.data(withJSONObject: ["method": "promoteNew", "action": action])
        else { return nil }
        return await withCheckedContinuation { continuation in
            send(data) { result, _ in
                guard let json = result as? String,
                      let body = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String:Any] else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: body["value"] as? String)
            }
        }
    }

    func send(_ request: Data, reply: @escaping (Any?, String?) -> Void) {
        queue.async {
            do {
                guard !self.closed else { throw CancellationError() }
                if self.child?.isRunning != true {
                    self.stop()
                    try self.start()
                }
                guard let child = self.child, let input = self.input, let output = self.output else {
                    throw CocoaError(.fileReadUnknown)
                }
                // A hung CLI must not hold the page or orphan the worker.
                let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
                defer { timeout.cancel() }
                try input.write(contentsOf: request + Data([10]))
                var line = Data()
                while line.last != 10 {
                    let block = output.availableData
                    guard !block.isEmpty, line.count + block.count <= 32 * 1024 * 1024 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    line.append(block)
                }
                guard let json = String(data: line, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                DispatchQueue.main.async { reply(json, nil) }
            } catch {
                self.stop()
                DispatchQueue.main.async { reply(nil, "Hub unavailable") }
            }
        }
    }
}

struct HubWebView: NSViewRepresentable {
    let onOpen: () -> Void

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let pipe = HubPipe.acquire()
        let onOpen: () -> Void
        var showProjects: (() -> Void)?
        var didLoad: (() -> Void)?
        private var route = HubRouteReader()

        private func context(_ command: String, reply: @escaping (Any?, String?) -> Void) {
            let defaults = UserDefaults.standard
            if command == "dismissGuide" { defaults.set(true, forKey: "hub.dismissedGuide") }
            if command == "finishNew" { SessionHubDock.shared.cancelNew() }
            let user = FileManager.default.homeDirectoryForCurrentUser
            let logs = user.appendingPathComponent("Library/Logs/com.openai.codex")
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first?.processIdentifier
            let dismissed = defaults.bool(forKey: "hub.dismissedGuide")
            let previous = route
            Task { @MainActor in
                let reader = await Task.detached(priority: .utility) {
                    var reader = previous
                    if let pid { reader.poll(pid: pid, root: logs, now: ProcessInfo.processInfo.systemUptime) }
                    return reader
                }.value
                self.route = reader
                let value: [String:Any] = [
                    "current": pid == nil ? "" : (reader.selected ?? ""),
                    "dismissed": dismissed,
                    "pending": SessionHubDock.shared.newChatState
                ]
                guard let json = try? JSONSerialization.data(withJSONObject: ["value":value]) else {
                    reply(nil, "Context unavailable")
                    return
                }
                reply(String(decoding:json,as: UTF8.self),nil)
            }
        }
        init(onOpen: @escaping () -> Void) { self.onOpen = onOpen }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { didLoad?() }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            HubWebView.load(webView)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, message.name == "sessionHub",
                  let body = message.body as? [String: Any],
                  let method = body["method"] as? String,
                  ["tree", "archives", "context", "dismissGuide", "finishNew", "skill", "copyPrompt", "summarize", "summaryStatus", "hubStatus", "holdInit", "reinitialize"].contains(method),
                  let data = try? JSONSerialization.data(withJSONObject: body),
                  data.count <= 65536 else {
                replyHandler(nil, "Invalid Hub request")
                return
            }
            if ["context", "dismissGuide", "finishNew"].contains(method) {
                context(method, reply: replyHandler)
                return
            }
            if method == "copyPrompt" {
                guard let text = body["action"] as? String, text.hasPrefix("$hub "), text.count <= 800 else {
                    replyHandler(nil, "Invalid prompt")
                    return
                }
                NSPasteboard.general.clearContents()
                let ok = NSPasteboard.general.setString(text, forType: .string)
                replyHandler(ok ? #"{"value":true}"# : #"{"error":"failed"}"#, nil)
                return
            }
            if method == "summarize" {
                guard let desktop = HubRuntime.desktop, let action = body["action"] as? [String: Any],
                      let id = action["id"] as? String, UUID(uuidString: id) != nil,
                      let wake = URL(string: "codex://threads/wake/" + id) else {
                    replyHandler(nil, "Invalid Hub")
                    return
                }
                pipe.send(data) { result, error in
                    guard let raw = result as? String,
                          let response = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                          let value = response["value"] as? [String: Any],
                          value["threadId"] as? String == id, value["state"] as? String == "queued" else {
                        replyHandler(result, error)
                        return
                    }
                    // Wake an existing Desktop queue. Never resume the chat in the reader.
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    NSWorkspace.shared.open([wake], withApplicationAt: desktop, configuration: config) { app, _ in
                        DispatchQueue.main.async {
                            replyHandler(app == nil ? #"{"value":{"state":"wakeFailed"}}"# : raw, nil)
                        }
                    }
                }
                return
            }
            pipe.send(data, reply: replyHandler)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.request.url?.absoluteString == "about:blank", action.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
               action.request.url?.absoluteString == "sessionhub://hide" {
                showProjects?()
                return
            }
            if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
               let url = action.request.url, let chat = SessionHubDock.NewChat(url) {
                SessionHubDock.shared.openDesktop(newChat: chat, onOpen: onOpen)
                return
            }
            guard action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
                  let url = action.request.url, url.scheme == "codex", url.host == "threads",
                  let id = UUID(uuidString: url.lastPathComponent),
                  url.absoluteString.lowercased() == "codex://threads/" + id.uuidString.lowercased(),
                  let desktop = HubRuntime.desktop else { return }
            NSWorkspace.shared.open([url], withApplicationAt: desktop, configuration: .init()) { [weak self] app, _ in
                if app != nil { DispatchQueue.main.async { self?.onOpen() } }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onOpen: onOpen) }

    func makeNSView(context: Context) -> WKWebView {
        Self.makeTree(context.coordinator, openedByUser: true)
    }

    static func makeTree(_ coordinator: Coordinator, openedByUser: Bool = false) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Prompt on explicit entry, never when the dock restores in the background.
        if openedByUser {
            config.userContentController.addUserScript(WKUserScript(
                source: "window.hubEntry = true", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(coordinator, contentWorld: .page, name: "sessionHub")
        let web = HubTreeWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.allowsMagnification = false
        load(web)
        return web
    }

    static func load(_ web: WKWebView) {
        let page = try? String(contentsOf: HubRuntime.assets.appendingPathComponent("tree.html"), encoding: .utf8)
        web.loadHTMLString(page ?? "<p>缺少 Session Hub 资源。</p>", baseURL: nil)
    }

    func updateNSView(_ web: WKWebView, context: Context) {}

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.navigationDelegate = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "sessionHub", contentWorld: .page)
        coordinator.pipe.release()
    }
}

struct SessionHubView: View {
    var back: () -> Void
    var dismiss: () -> Void
    @State private var generation = 0
    @ObservedObject private var dock = SessionHubDock.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: back) { Image(systemName: "chevron.left") }.help("返回 Uranus")
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(UranusTheme.indigo)
                Text("Session Hub").font(.system(size: 14, weight: .semibold))
                Spacer()
                if HubRuntime.desktop != nil {
                    Button(dock.enabled ? "停用吸附" : "吸附侧栏") {
                        dock.toggle()
                        if dock.enabled { dismiss() }
                    }.font(.system(size: 12)).foregroundStyle(UranusTheme.indigo)
                }
                Button { generation += 1 } label: { Image(systemName: "arrow.clockwise") }.help("重新连接会话树")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: 44)
            Divider()

            if HubRuntime.executable("node") != nil && HubRuntime.executable("codex-cli/bin/codex") != nil {
                HubWebView(onOpen: dismiss).id(generation)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("未找到 Codex 运行环境", systemImage: "macwindow",
                    description: Text("需要在应用程序目录安装含 Node 和 Codex CLI 的 ChatGPT 或 Codex。"))
            }
        }
        .foregroundStyle(UranusTheme.textPrimary)
    }
}
