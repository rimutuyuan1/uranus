import AppKit
import ApplicationServices
import WebKit
import Combine

final class HubTreeWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ReturnButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class HubWindow: NSPanel {
    var allowPress: (() -> Bool)?
    private var blocked = Set<Int>()
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            blocked.remove(event.buttonNumber)
            if allowPress?() == false {
                blocked.insert(event.buttonNumber)
                return
            }
        case .leftMouseDragged, .rightMouseDragged:
            if blocked.contains(event.buttonNumber) { return }
        case .leftMouseUp, .rightMouseUp:
            if blocked.remove(event.buttonNumber) != nil { return }
        default: break
        }
        super.sendEvent(event)
    }

    init(badge: Bool) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
                   styleMask: badge ? [.borderless, .nonactivatingPanel] : [.borderless],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        hasShadow = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = !badge
        backgroundColor = badge ? .clear : .windowBackgroundColor
        title = "Uranus · Session Hub"
    }
}

private final class DockHandle: NSView {
    var edge = HubDockLayout.Edge.top
    var begin: (() -> Void)?
    var drag: ((CGPoint) -> Void)?
    var end: (() -> Void)?
    private var origin = CGPoint.zero
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: edge == .right ? .resizeLeftRight : .resizeUpDown)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard edge == .top else { return }
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: CGRect(x: bounds.midX - 13, y: 4, width: 26, height: 2),
                     xRadius: 1, yRadius: 1).fill()
    }
    override func mouseDown(with event: NSEvent) { origin = NSEvent.mouseLocation; begin?() }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        drag?(CGPoint(x: p.x-origin.x, y: p.y-origin.y))
    }
    override func mouseUp(with event: NSEvent) { end?() }
}

@MainActor
final class SessionHubDock: NSObject, ObservableObject {
    static let shared = SessionHubDock()
    @Published private(set) var enabled = false
    @Published private(set) var collapsed = false
    private let defaults = UserDefaults.standard
    private let workspace = NSWorkspace.shared
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    private let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/com.openai.codex")
    private var panel: HubWindow?
    private var badge: HubWindow?
    private var tree: WKWebView?
    private var bridge: HubWebView.Coordinator?
    private var handles: [DockHandle] = []
    private var timer: Timer?
    private var layout = HubDockLayout()
    private var prefs = HubSidebarPreferences()
    private var overlays = HubDockOverlays()
    private var route = HubRouteReader()
    private var creation: Task<Void, Never>?
    private(set) var newChatState = ""
    private var selection: String?
    private var lastHover: CGPoint?
    private var lastFrame = CGRect.zero
    private var lastLift: CGFloat = 0
    private var nextSync: TimeInterval = 0
    private var nextPrefs: TimeInterval = 0
    private var nextRoute: TimeInterval = 0
    private var nextProbe: TimeInterval = 0
    private var nextTrust: TimeInterval = 0
    private var nextLegacy: TimeInterval = 0
    private var trusted = false
    private var metadataPending = false
    private var probePending = false
    private var preview = HubPreviewState()
    private var previewPending = false
    private var accessibilityPID: pid_t?
    private var enhancedAccess: HubAccessibility.EnhancedAccess?
    private let tracePreview = ProcessInfo.processInfo.arguments.contains("--trace-hub-preview")
    private var lastPreviewTrace = ""
    private var nextPreview: TimeInterval = 0
    private var lastRelease: UInt32 = 0
    private var backgroundPinned = false
    private var wheel: CFMachPort?
    private var wheelRect: CGRect?
    private var wheelDelta = 0.0
    private var host: Host?
    private var focusedID: CGWindowID?
    private struct Host: Equatable {
        let pid: pid_t
        let number: CGWindowID
        let bounds: CGRect
    }

    private var legacy: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "local.sessionhub.panel").first
    }

    func restore() {
        if defaults.bool(forKey: "hub.docked"), legacy == nil { start() }
    }

    func toggle() {
        if enabled { stop(); defaults.set(false, forKey: "hub.docked"); return }
        openDesktop()
    }

    // Only these four links can open a draft. The page cannot supply arbitrary
    // prompt text, a project, or a send action through Desktop's URL handler.
    struct NewChat {
        let language: String
        let groupOnly: Bool
        let url: URL

        init?(_ link: URL) {
            let lang = link.lastPathComponent
            guard ["zh", "en"].contains(lang) else { return nil }
            let group = link.absoluteString == "sessionhub://new/group/" + lang
            guard group || link.absoluteString == "sessionhub://new/init/" + lang else { return nil }
            var draft = URLComponents(string: "codex://threads/new")!
            let prompt = lang == "zh" ? (group ? "这个会话的主题是" : "这个 Hub 负责")
                                      : (group ? "This chat is about " : "This Hub is for ")
            draft.queryItems = [URLQueryItem(name: "prompt", value: prompt)]
            guard let url = draft.url else { return nil }
            self.url = url
            language = lang
            groupOnly = group
        }
    }

    func openDesktop(newChat: NewChat? = nil, onOpen: @escaping () -> Void = {}) {
        guard let desktop = HubRuntime.desktop, HubRuntime.executable("node") != nil,
              HubRuntime.executable("codex-cli/bin/codex") != nil else {
            showNotice("没有找到兼容的 Codex 桌面端。")
            return
        }
        guard newChatState != "saving" else { return }
        Task { @MainActor in
            if let old = legacy {
                let alert = NSAlert()
                alert.messageText = "切换到 Uranus 内置侧栏？"
                alert.informativeText = "将退出独立的 Session Hub，保留它的应用和布局。不会重启 Codex。"
                alert.addButton(withTitle: "切换侧栏")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn, old.terminate() else { return }
                for _ in 0..<50 where !old.isTerminated { try? await Task.sleep(nanoseconds: 100_000_000) }
                guard old.isTerminated else { showNotice("原侧栏尚未退出，未开启第二个侧栏。"); return }
            }
            do {
                if let newChat {
                    cancelNew()
                    let opened = Date()
                    let app = try await workspace.open([newChat.url], withApplicationAt: desktop, configuration: .init())
                    start()
                    if collapsed { switchTree() }
                    watchDraft(newChat, pid: app.processIdentifier, opened: opened)
                    onOpen()
                } else {
                    _ = try await workspace.openApplication(at: desktop, configuration: .init())
                    start()
                }
            } catch { showNotice("无法打开 Codex。") }
        }
    }

    private func setNewState(_ state: String) {
        newChatState = state
        tree?.evaluateJavaScript("window.newChatChanged?.()", completionHandler: nil)
    }

    func cancelNew() {
        creation?.cancel()
        creation = nil
        setNewState("")
    }

    private func watchDraft(_ chat: NewChat, pid: pid_t, opened: Date) {
        creation?.cancel()
        setNewState("waiting")
        let root = logs
        creation = Task { @MainActor in
            var reader = HubRouteReader(pid: pid, draft: HubDraft(opened: opened))
            for _ in 0..<3600 {
                let previous = reader
                reader = await Task.detached(priority: .utility) {
                    var next = previous
                    next.poll(pid: pid, root: root, now: ProcessInfo.processInfo.systemUptime)
                    return next
                }.value
                guard !Task.isCancelled else { return }
                guard NSRunningApplication(processIdentifier: pid) != nil else { break }
                switch reader.draft?.state {
                case .waiting:
                    // Unsupported Desktop versions may never emit a draft token.
                    if reader.draft?.attached != true && Date().timeIntervalSince(opened) > 16 { break }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if Task.isCancelled { return }
                    continue
                case .saved(let id):
                    setNewState("saving")
                    let pipe = HubPipe.acquire()
                    defer { pipe.release() }
                    for _ in 0..<20 {
                        guard !Task.isCancelled else { return }
                        let result = await pipe.promoteNew(id, opened: opened, chat: chat)
                        guard !Task.isCancelled else { return }
                        if result == "created" {
                            defaults.set(true, forKey: "hub.dismissedGuide")
                            setNewState("")
                            tree?.evaluateJavaScript("window.newHubCreated?.()", completionHandler: nil)
                            return
                        }
                        if result != "waiting" { break }
                        try? await Task.sleep(nanoseconds: 750_000_000)
                    }
                case .abandoned:
                    setNewState("")
                    return
                case nil: break
                }
                break
            }
            if !Task.isCancelled { setNewState("manual") }
        }
    }

    private func showNotice(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        nextTrust = 0
    }

    func resetLayout() {
        layout = HubDockLayout()
        layout.top += 31 * CGFloat(prefs.pinned)
        layout.shortcutRows = prefs.pinned
        saveLayout()
        nextSync = 0
    }

    private func saveLayout() {
        if let data = try? JSONEncoder().encode(layout) { defaults.set(data, forKey: "hub.layout") }
    }

    func switchTree() {
        collapsed.toggle()
        defaults.set(collapsed, forKey: "hub.collapsed")
        hide()
        nextSync = 0
        follow()
    }

    var pinned: Bool { backgroundPinned }
    func togglePin() {
        backgroundPinned.toggle()
        defaults.set(backgroundPinned, forKey: "hub.pin")
        nextSync = 0
    }

    private func start() {
        guard !enabled, HubRuntime.executable("node") != nil, HubRuntime.executable("codex-cli/bin/codex") != nil else { return }
        enabled = true
        defaults.set(true, forKey: "hub.docked")
        collapsed = defaults.bool(forKey: "hub.collapsed")
        backgroundPinned = defaults.bool(forKey: "hub.pin")
        let old = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/codex-session-hub/panel-offsets.json")
        let saved = defaults.data(forKey: "hub.layout") ?? (try? Data(contentsOf: old))
        if let saved, let value = try? JSONDecoder().decode(HubDockLayout.self, from: saved) {
            layout = value
        } else { layout = HubDockLayout(shortcutRows: 0) }
        lastRelease = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp)
        let clock = Timer(timeInterval: 1.0/45.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        nextSync = 0
        follow()
    }

    private func makeWindows() {
        let panel = HubWindow(badge: false)
        let badge = HubWindow(badge: true)
        self.panel = panel
        self.badge = badge
        let button = ReturnButton(title: "Hub", target: self, action: #selector(returnToTree))
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.contentTintColor = .white
        button.wantsLayer = true
        button.layer?.cornerRadius = 10
        button.layer?.backgroundColor = NSColor.darkGray.cgColor
        button.toolTip = "显示会话树"
        badge.contentView = button
        for surface in [panel,badge] { surface.allowPress = { [weak self] in self?.canClick() ?? false } }

        let bridge = HubWebView.Coordinator(onOpen: {})
        self.bridge = bridge
        bridge.showProjects = { [weak self] in self?.switchTree() }
        bridge.didLoad = { [weak self] in
            self?.tree?.evaluateJavaScript("window.enableDock?.()", completionHandler: nil)
            self?.sendSelection()
        }
        let tree = HubWebView.makeTree(bridge)
        self.tree = tree
        panel.contentView?.addSubview(tree)
        for edge in [HubDockLayout.Edge.top, .bottom, .right] {
            let handle = DockHandle(frame: .zero)
            handle.edge = edge
            var initial = layout
            handle.begin = { [weak self] in if let self { initial = self.layout } }
            handle.drag = { [weak self] delta in
                guard let self, let host = self.host else { return }
                self.layout = initial.resized(edge, delta: delta, width: self.prefs.width, height: host.bounds.height)
                self.nextSync = 0
                self.follow()
            }
            handle.end = { [weak self] in self?.saveLayout() }
            panel.contentView?.addSubview(handle)
            handles.append(handle)
        }
    }

    @objc private func returnToTree() {
        switchTree()
        tree?.evaluateJavaScript("window.openHub?.()", completionHandler: nil)
    }

    private func hide() {
        wheelRect = nil
        wheelDelta = 0
        if panel?.isVisible == true { panel?.orderOut(nil) }
        if badge?.isVisible == true { badge?.orderOut(nil) }
        lastHover = nil
    }

    private func disposeWindows() {
        hide()
        if let web = tree, let bridge { HubWebView.dismantleNSView(web, coordinator: bridge) }
        tree = nil
        bridge = nil
        handles.removeAll()
        panel = nil
        badge = nil
        host = nil
        selection = nil
        route = HubRouteReader()
        overlays = HubDockOverlays()
        removeWheel()
    }

    func stop() {
        cancelNew()
        enabled = false
        timer?.invalidate()
        timer = nil
        enhancedAccess = nil
        accessibilityPID = nil
        disposeWindows()
    }

    private func currentHost() -> Host? {
        let clients = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        let pids = Set(clients.filter { !$0.isHidden }.map(\.processIdentifier))
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] else { return nil }
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let values = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: values as CFDictionary),
                  bounds.width >= 600, bounds.height >= 360,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            return Host(pid: pid, number: number, bounds: bounds)
        }
        return nil
    }

    private func canClick() -> Bool {
        guard let host, host == currentHost(), !overlays.editing, !preview.visible else { return false }
        let pid = workspace.frontmostApplication?.processIdentifier
        if pid == host.pid || (pid == ownPID && focusedID == host.number) { return true }
        NSRunningApplication(processIdentifier: host.pid)?.activate(options: [])
        return false
    }

    private func sendSelection() {
        let literal = selection.map { "'"+$0+"'" } ?? "null"
        tree?.evaluateJavaScript("window.dockSelect?.(\(literal))", completionHandler: nil)
    }

    private func metadata(_ host: Host, now: TimeInterval) {
        guard !metadataPending, now >= nextRoute else { return }
        metadataPending = true
        nextRoute = now + 0.15
        let readPrefs = now >= nextPrefs
        if readPrefs { nextPrefs = now + (overlays.editing ? 0.2 : 0.65) }
        let home = codexHome, root = logs, previous = route
        Task { @MainActor in
            let (reader, fresh) = await Task.detached(priority: .utility) {
                var reader = previous
                reader.poll(pid: host.pid, root: root, now: now)
                return (reader, readPrefs ? HubSidebarPreferences.read(home: home) : nil)
            }.value
            metadataPending = false
            guard enabled, self.host?.pid == host.pid else { return }
            let changedScreen = reader.inSettings != route.inSettings
            route = reader
            if changedScreen {
                overlays = HubDockOverlays()
                nextSync = 0
                if reader.inSettings { hide() }
            }
            if let fresh {
                prefs = fresh
                let before = layout
                layout.synchronize(rows: fresh.pinned)
                if before != layout { saveLayout() }
            }
            if selection != reader.selected { selection = reader.selected; sendSelection() }
        }
    }

    private func checkPreview(_ host: Host, now: TimeInterval, released: Bool) {
        guard trusted else {
            preview = HubPreviewState()
            enhancedAccess = nil
            accessibilityPID = nil
            return
        }
        if released { nextPreview = 0 }
        guard !previewPending, now >= nextPreview else { return }
        previewPending = true
        let debug = tracePreview
        let configure = accessibilityPID != host.pid
        if configure { enhancedAccess = nil }
        let canRequest = enhancedAccess == nil
        accessibilityPID = host.pid
        nextPreview = now + (released || preview.visible ? 0.12 : 0.6)
        Task { @MainActor in
            let (result, request) = await Task.detached(priority: .utility) {
                if configure { HubAccessibility.enableWebAccessibility(pid: host.pid) }
                let probe = HubAccessibility.previewSignals(pid: host.pid, window: host.bounds, debug: debug)
                let access = canRequest && probe.needsWebTree ? HubAccessibility.EnhancedAccess(pid: host.pid) : nil
                return (probe, access)
            }.value
            previewPending = false
            guard enabled, trusted, self.host?.pid == host.pid, accessibilityPID == host.pid else { return }
            if let request { enhancedAccess = request }
            guard self.host == host else { return }
            let wasVisible = preview.visible
            preview.observe(result.visible, sidebar: result.sidebar)
            if debug {
                let access = enhancedAccess?.status ?? "default"
                let trace = "\(preview.visible) \(result.sidebar) \(result.reason) web=\(access)"
                if lastPreviewTrace != trace {
                    lastPreviewTrace = trace
                    NSLog("HubPreview %@", trace)
                }
            }
            if preview.visible != wasVisible {
                nextSync = 0
                nextPreview = 0
                if preview.visible {
                    overlays = HubDockOverlays()
                    hide()
                }
            }
        }
    }

    private func probe(_ host: Host, width: CGFloat, now: TimeInterval) {
        guard trusted, !probePending, now >= nextProbe,
              overlays.editing || now < overlays.armedUntil || overlays.footer != nil else { return }
        let editor = overlays.editing || now < overlays.armedUntil
        let footer = editor ? nil : overlays.footer
        let generation = overlays.generation
        nextProbe = now + 0.16
        probePending = true
        Task { @MainActor in
            let value = await Task.detached(priority: .utility) {
                HubAccessibility.measure(pid: host.pid, window: host.bounds, width: width, footer: footer)
            }.value
            probePending = false
            guard enabled, self.host == host, generation == overlays.generation else { return }
            if editor { overlays.observeEditor(value.map { $0 > 0 }) }
            else { overlays.observeFooter(value) }
        }
    }

    private func removeWheel() {
        if let wheel { CFMachPortInvalidate(wheel) }
        wheel = nil
        wheelRect = nil
        wheelDelta = 0
    }

    private func installWheel(pid: pid_t) {
        guard trusted, wheel == nil else { return }
        // A PID-scoped scroll-only tap. Never observe keystrokes or other apps.
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let dock = Unmanaged<SessionHubDock>.fromOpaque(info).takeUnretainedValue()
            let consumed = MainActor.assumeIsolated { dock.receiveWheel(type, event) }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreateForPid(pid: pid, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
                                               callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return }
        wheel = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func receiveWheel(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout, let wheel { CGEvent.tapEnable(tap: wheel, enable: true) }
        guard type == .scrollWheel, let rect = wheelRect, rect.contains(event.location),
              event.flags.intersection([.maskCommand, .maskControl]).isEmpty,
              panel?.isVisible == true, !collapsed else { return false }
        var delta = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        if delta == 0 { delta = 32 * event.getDoubleValueField(.scrollWheelEventDeltaAxis1) }
        wheelDelta -= delta
        return delta < 0
    }

    private func follow() {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if wheelDelta != 0 {
            tree?.evaluateJavaScript("window.dockScroll?.(\(wheelDelta))", completionHandler: nil)
            wheelDelta = 0
        }
        let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp)
        var released = count != lastRelease
        lastRelease = count
        if now < nextSync && !released { return }
        nextSync = now + 0.1
        if now >= nextLegacy {
            nextLegacy = now + 2
            if legacy != nil { stop(); return }
        }
        let active = workspace.frontmostApplication
        let pid = active?.processIdentifier
        if active?.bundleIdentifier != "com.openai.codex" && pid != ownPID && !backgroundPinned {
            focusedID = nil
            hide()
            if let host, NSRunningApplication(processIdentifier: host.pid) == nil { disposeWindows() }
            nextSync = now + 0.3
            return
        }
        guard let target = currentHost() else {
            if host != nil { disposeWindows() }
            nextSync = now + 0.25
            return
        }
        let moved = host != target
        if host?.number != target.number || host?.pid != target.pid {
            removeWheel()
            nextTrust = 0
            nextPrefs = 0
            nextPreview = 0
            preview = HubPreviewState()
            overlays = HubDockOverlays()
            focusedID = nil
            released = false
        }
        host = target
        if pid != ownPID { focusedID = pid == target.pid ? target.number : nil }
        if now >= nextTrust {
            nextTrust = now + 2
            trusted = AXIsProcessTrusted()
            if trusted { installWheel(pid: target.pid) }
            else { removeWheel() }
        }
        metadata(target, now: now)
        // Continue reading routes while both surfaces and wheel routing are suspended.
        if route.inSettings { hide(); return }
        // Keep probing while hidden, including on Escape and keyboard-only opens.
        checkPreview(target, now: now, released: released)
        if preview.visible { hide(); return }
        let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
        guard let frame = layout.frame(window: target.bounds, screenHeight: screenHeight, width: prefs.width)
            else { hide(); return }
        if panel == nil { makeWindows() }
        guard let panel, let badge, let tree else { return }
        let pointer = NSEvent.mouseLocation
        let local = CGPoint(x: pointer.x - target.bounds.minX, y: screenHeight - pointer.y - target.bounds.minY)
        let width = frame.width + 10 + layout.inset
        let pressing = NSEvent.pressedMouseButtons & 1 != 0
        var lift: CGFloat = 0
        wheelRect = nil
        if pid == target.pid {
            let wasEditing = overlays.editing
            let escape = (wasEditing || overlays.clicked) && CGEventSource.keyState(.combinedSessionState, key: 53)
            lift = overlays.update(point: local, width: width, height: target.bounds.height, bottom: layout.bottom,
                                   rows: prefs.pinned, total: prefs.total, released: released, escape: escape, now: now)
            probe(target, width: width, now: now)
            if wasEditing && !overlays.editing { nextPrefs = 0 }
        } else if !overlays.editing {
            overlays = HubDockOverlays()
        }
        if overlays.editing { hide(); nextSync = now + 0.02; return }
        if collapsed {
            panel.orderOut(nil)
            let rect = HubDockLayout.badge(frame)
            if badge.frame != rect { badge.setFrame(rect, display: true) }
            if !badge.isVisible { badge.orderFrontRegardless() }
            return
        }
        if pressing && !overlays.clicked { lift = lastLift }
        guard frame.height - lift >= 20 else { hide(); return }
        if badge.isVisible { badge.orderOut(nil) }
        if frame != lastFrame || lift != lastLift || !panel.isVisible {
            lastFrame = frame
            lastLift = lift
            let w = frame.width, h = frame.height
            panel.setFrame(CGRect(x: frame.minX, y: frame.minY + lift, width: w, height: h-lift), display: false)
            tree.frame = CGRect(x: 0, y: 5-lift, width: w-4, height: h-15)
            handles[0].frame = CGRect(x: 0, y: h-lift-10, width: w, height: 10)
            handles[1].frame = CGRect(x: 0, y: 0, width: w, height: 5)
            handles[1].isHidden = lift > 0
            handles[2].frame = CGRect(x: w-4, y: 5, width: 4, height: h-lift-15)
            panel.displayIfNeeded()
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
        if lift == 0 && overlays.footer == nil && pid == target.pid {
            wheelRect = layout.wheelArea(window: target.bounds, width: width)
        }
        let point: CGPoint? = panel.frame.contains(pointer)
            ? CGPoint(x: floor(pointer.x-frame.minX), y: floor(frame.maxY-10-pointer.y)) : nil
        if point != lastHover {
            lastHover = point
            let literal = point.map { "[\($0.x),\($0.y)]" } ?? "null"
            tree.evaluateJavaScript("window.dockHover?.(\(literal))", completionHandler: nil)
        }
        if point != nil || moved || pressing { nextSync = now + 0.02 }
    }
}
