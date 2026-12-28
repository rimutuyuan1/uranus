import AppKit
import ApplicationServices
import SQLite3

struct HubSidebarPreferences: Equatable {
    var width: CGFloat = 240
    var pinned = 0
    var total = 8

    static func read(home: URL) -> Self? {
        var connection: OpaquePointer?
        let file = home.appendingPathComponent(".codex-global-state.sqlite")
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        let sql = """
            SELECT key, value FROM settings WHERE key IN
            ('sidebar-width','sidebar-customization-snapshots-v2','sidebar-mcp-destination-discovery-by-account-id-v1')
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var settings: [String: Any] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let key = sqlite3_column_text(statement, 0),
                  let text = sqlite3_column_text(statement, 1) else { continue }
            let data = Data(bytes: text, count: Int(sqlite3_column_bytes(statement, 1)))
            settings[String(cString: key)] = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        }
        guard !settings.isEmpty else { return nil }
        var prefs = Self()
        if let width = settings["sidebar-width"] as? NSNumber, (160...800).contains(width.doubleValue) {
            prefs.width = floor(CGFloat(width.doubleValue))
        }
        let profiles = settings["sidebar-mcp-destination-discovery-by-account-id-v1"] as? [String: [String: Any]]
        let snapshots = settings["sidebar-customization-snapshots-v2"] as? [String: [String: Any]]
        var counts: (Int, Int)?
        for (account, snapshot) in snapshots ?? [:] {
            guard let order = snapshot["order"] as? [String], !order.isEmpty,
                  let overrides = snapshot["pinOverrides"] as? [String: Bool] else { continue }
            let parts = try? JSONSerialization.jsonObject(with: Data(account.utf8)) as? [String]
            let defaults = profiles?[parts?.first ?? ""]?["defaultPinnedIds"] as? [String] ?? []
            let pinned = order.filter { overrides[$0] ?? defaults.contains($0) }.count
            if let prior = counts, prior != (pinned, order.count) { return nil }
            counts = (pinned, order.count)
        }
        if let counts { prefs.pinned = counts.0; prefs.total = counts.1 }
        return prefs
    }
}

// A new Desktop chat keeps its temporary conversation token when the first
// message resolves to a saved local UUID. Never guess from list recency.
struct HubDraft {
    enum State: Equatable { case waiting, saved(String), abandoned }
    private(set) var state: State = .waiting
    private var token: UUID?
    var attached: Bool { token != nil }
    private var window: String?
    let start: String
    let deadline: String

    init(opened: Date) {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        start = format.string(from: opened)
        deadline = format.string(from: opened.addingTimeInterval(15))
    }

    mutating func observe(_ text: String, path: String, selected: String?, window: String) {
        let stamp = String(text.prefix(24))
        guard state == .waiting, stamp >= start, self.window == nil || self.window == window else { return }
        let prefix = " conversationId=client-new-thread:"
        let id = text.range(of: prefix).flatMap {
            UUID(uuidString: String(text[$0.upperBound...].prefix(while: { $0 != " " })))
        }
        if token == nil {
            guard stamp <= deadline, path == "/", let id else { return }
            self.window = window
            token = id
            return
        }
        guard let id, id == token else { state = .abandoned; return }
        if let selected { state = .saved(selected) }
        else if path != "/" && path.lowercased() != "/local/client-new-thread:" + id.uuidString.lowercased() {
            state = .abandoned
        }
    }
}

/// Only the Desktop route event determines selection. No log contents are
/// persisted or passed into the web view, only a validated local UUID.
struct HubRouteReader {
    private var file: URL?
    private var offset: UInt64 = 0
    private var remainder = Data()
    private var nextScan: TimeInterval = 0
    private(set) var selected: String?
    private(set) var inSettings = false
    private var pid: pid_t?
    private(set) var draft: HubDraft?

    init(pid: pid_t? = nil, draft: HubDraft? = nil) {
        self.pid = pid
        self.draft = draft
    }

    private static let route = try! NSRegularExpression(
        pattern: #"^\d{4}-\d\d-\d\dT[0-9:.]+Z info \[electron-message-handler\] IAB_LIFECYCLE received browser sidebar owner sync [^\r\n]*? ownerRoutePath=([^ \r\n]+) windowId=(\d+)\s*$"#)

    mutating func poll(pid: pid_t, root: URL, now: TimeInterval) {
        if self.pid != pid { self = Self(); self.pid = pid }
        if now >= nextScan {
            nextScan = now + 1
            let calendar = Calendar(identifier: .gregorian)
            var latest: (URL, Date)?
            for days in [0, -1] {
                guard let date = calendar.date(byAdding: .day, value: days, to: Date()) else { continue }
                let folder = String(format: "%04d/%02d/%02d", calendar.component(.year, from: date),
                                    calendar.component(.month, from: date), calendar.component(.day, from: date))
                let urls = try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder),
                                                                      includingPropertiesForKeys: [.contentModificationDateKey])
                for url in urls ?? [] where url.pathExtension == "log" && url.lastPathComponent.hasPrefix("codex-desktop-")
                    && url.lastPathComponent.contains("-\(pid)-t0-") {
                    let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    if modified > (latest?.1 ?? .distantPast) { latest = (url, modified) }
                }
            }
            if latest?.0 != file { file = latest?.0; offset = 0; remainder.removeAll() }
        }
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            if size == offset { return }
            let maxRead: UInt64 = 2 * 1024 * 1024
            if size < offset || size - offset > maxRead {
                remainder.removeAll()
                offset = size > maxRead ? size - maxRead : 0
            }
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: Int(size - offset)) ?? Data()
            offset += UInt64(data.count)
            remainder.append(data)
            guard let last = remainder.lastIndex(of: 10) else {
                remainder = Data(remainder.suffix(2048))
                return
            }
            let complete = remainder[..<last]
            remainder = Data(remainder[(last+1)...].suffix(2048))
            let lines = complete.split(separator: 10)
            for i in lines.indices {
                let line = lines[draft == nil ? lines.count - 1 - i : i]
                guard line.count < 4096 else { continue }
                let text = String(decoding: line, as: UTF8.self)
                guard text.contains("ownerRoutePath="),
                      let match = Self.route.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { continue }
                let path = text[range].prefix(while: { $0 != "?" && $0 != "#" }).split(separator: "/")
                inSettings = path.first == "settings"
                selected = path.count == 2 && path[0] == "local"
                    ? UUID(uuidString: String(path[1]))?.uuidString.lowercased() : nil
                guard draft != nil, let window = Range(match.range(at: 2), in: text) else { return }
                let cleanPath = text[range].prefix(while: { $0 != "?" && $0 != "#" })
                draft?.observe(text, path: String(cleanPath), selected: selected, window: String(text[window]))
            }
        } catch { nextScan = 0 }
    }
}

enum HubAccessibility {
    private static func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
    private static func geometry(_ element: AXUIElement) -> CGRect? {
        guard let pos = attr(element, "AXPosition"), let size = attr(element, "AXSize"),
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &p),
              AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    // The image lightbox is a viewport-sized web dialog in the existing
    // window. Chromium exposes role=dialog as AXGroup + AXApplicationDialog.
    // Geometry fallback for viewers with no recognizable toolbar.
    static func coversWindow(role: String, subrole: String?, modal: Bool,
                             rect: CGRect, window: CGRect) -> Bool {
        guard role == "AXDialog" || role == "AXSheet" ||
                (role == "AXGroup" && (modal || subrole == "AXApplicationDialog" ||
                                       subrole == "AXDialog" || subrole == "AXSystemDialog"))
        else { return false }
        // Allow for the title bar and transition insets. Inline images,
        // sidebar editors and ordinary small dialogs must not hide the dock.
        let overlap = rect.intersection(window)
        return overlap.width >= window.width * 0.9 && overlap.height >= window.height * 0.84
    }

    // The global viewer has a close button, download button and zoom menu
    // in the title bar. Validate a row of distinct controls, not their labels.
    static func previewToolbar(close: CGRect, download: CGRect, zoom: CGRect, window: CGRect) -> Bool {
        let scale = close.height / 32
        guard (0.65...1.8).contains(scale),
              abs(window.maxX - close.midX - 24 * scale) <= 9,
              abs(close.midY - window.minY - 24 * scale) <= 9,
              abs(close.width - close.height) <= 6,
              abs(download.width - close.width) <= 6,
              (36 * scale...160 * scale).contains(zoom.width) else { return false }
        for button in [download, zoom] {
            if abs(button.midY - close.midY) > 4 || abs(button.height - close.height) > 6 { return false }
        }
        return (-1...16).contains(close.minX - download.maxX) &&
               (-1...16).contains(download.minX - zoom.maxX)
    }

    // Electron may expose only the native window until an assistive client
    // requests the web accessibility tree. Scope the request to this process.
    static func enableWebAccessibility(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        if attr(app, "AXManualAccessibility") as? Bool != true {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    // A full-window Chromium scroll area is present in normal chat too.
    // Request the web tree in that case, but never treat the shell as a modal.
    static func isShell(_ role: String?, frame: CGRect, window: CGRect) -> Bool {
        guard role == "AXScrollArea" || role == "AXWebArea" || role == "AXWindow" else { return false }
        let overlap = frame.intersection(window)
        return overlap.width >= window.width * 0.9 && overlap.height >= window.height * 0.84
    }

    // Chromium counts enhanced UI requests and may take two seconds to
    // materialize the tree. Keep a single request across polls and balance
    // only our own successful write when the dock stops or the host changes.
    final class EnhancedAccess: @unchecked Sendable {
        private let app: AXUIElement
        private let key = "AXEnhancedUserInterface" as CFString
        private let acquired: Bool
        let status: String

        init(pid: pid_t) {
            let target = AXUIElementCreateApplication(pid)
            app = target
            AXUIElementSetMessagingTimeout(target, 0.1)
            if HubAccessibility.attr(target, "AXEnhancedUserInterface") as? Bool == true {
                acquired = false
                status = "active"
            } else {
                let result = AXUIElementSetAttributeValue(target, key, kCFBooleanTrue)
                acquired = result == .success
                status = "request-\(result.rawValue)"
            }
        }

        deinit {
            if acquired { AXUIElementSetAttributeValue(app, key, kCFBooleanFalse) }
        }
    }

    static func viewerLabel(_ label: String) -> Bool {
        switch label {
        case "Close viewer", "Close image preview", "关闭查看器", "关闭图片预览",
             "關閉檢視器", "關閉圖像預覽": return true
        default: return false
        }
    }

    struct PreviewProbe {
        var visible: Bool?
        var sidebar: HubPreviewState.Sidebar = .unknown
        var reason: String = "none"
        var needsWebTree = false
    }

    static func previewSignals(pid: pid_t, window: CGRect, debug: Bool) -> PreviewProbe {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        func hit(_ x: CGFloat, _ y: CGFloat) -> AXUIElement? {
            var element: AXUIElement?
            let hit = AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &element)
            let local = hit == .success ? element : nil
            if let local, let role = attr(local, "AXRole") as? String,
               !["AXWindow", "AXScrollArea", "AXWebArea"].contains(role) { return local }
            // The app hit may stop at the Chromium shell. Prefer a deeper
            // system hit only if it belongs to this same process.
            let system = AXUIElementCreateSystemWide()
            var owner: pid_t = 0
            guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &element) == .success,
                  let element, AXUIElementGetPid(element, &owner) == .success, owner == pid else { return local }
            return element
        }
        let focus = attr(app, "AXFocusedUIElement")
        let focused: AXUIElement? = focus.flatMap {
            guard CFGetTypeID($0) == AXUIElementGetTypeID() else { return nil }
            return ($0 as! AXUIElement)
        }
        // Compare only the accessible name of a button. Never read text fields,
        // the image description or the chat. Only the match leaves this scope.
        func viewerClose(_ node: AXUIElement) -> Bool {
            guard attr(node, "AXRole") as? String == "AXButton" else { return false }
            for key in ["AXDescription", "AXTitle", "AXHelp"] {
                if let label = attr(node, key) as? String, viewerLabel(label) { return true }
            }
            return false
        }
        let corner = hit(window.maxX - 24, window.minY + 24)
        if let focused, viewerClose(focused),
           let frame = geometry(focused), window.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return PreviewProbe(visible: true, reason: "focusedClose")
        }
        func button(_ start: AXUIElement?) -> AXUIElement? {
            guard var node = start else { return nil }
            for _ in 0..<5 {
                guard let role = attr(node, "AXRole") as? String else { break }
                if ["AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXComboBox"].contains(role) {
                    return node
                }
                if ["AXWebArea", "AXWindow", "AXApplication"].contains(role) { break }
                guard let parent = attr(node, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = parent as! AXUIElement
            }
            return nil
        }
        let closeNode = button(corner)
        if let closeNode, viewerClose(closeNode) {
            return PreviewProbe(visible: true, reason: "cornerClose")
        }
        if let close = closeNode.flatMap(geometry),
           (20...58).contains(close.height),
           let download = button(hit(close.midX - 1.2 * close.height, close.midY)).flatMap(geometry),
           let zoom = button(hit(download.minX - 0.8 * close.height, close.midY)).flatMap(geometry),
           previewToolbar(close: close, download: download, zoom: zoom, window: window) {
            return PreviewProbe(visible: true, reason: "toolbar")
        }
        // Sample outside our panel, at the native new-chat and account rows.
        // Modal backdrops sometimes expose only a generic group or web area.
        func sidebar() -> HubPreviewState.Sidebar {
            let x = window.minX + 48
            guard let top = hit(x, window.minY + 115), let bottom = hit(x, window.maxY - 22),
                  let a = geometry(top), let b = geometry(bottom) else { return .unknown }
            if a.height > 0 && b.height > 0 && a.height < 66 && b.height < 66 { return .controls }
            guard let topRole = attr(top, "AXRole") as? String, let bottomRole = attr(bottom, "AXRole") as? String,
                  !isShell(topRole, frame: a, window: window),
                  !isShell(bottomRole, frame: b, window: window),
                  !["AXWindow", "AXApplication"].contains(topRole),
                  !["AXWindow", "AXApplication"].contains(bottomRole) else { return .unknown }
            if a.intersection(window).height >= window.height * 0.8 &&
               b.intersection(window).height >= window.height * 0.8 &&
               min(a.width, b.width) >= window.width * 0.85 { return .covered }
            return .unknown
        }
        func containsDialog(_ start: AXUIElement) -> Bool? {
            var node = start
            for _ in 0..<22 {
                guard let role = attr(node, "AXRole") as? String else { return nil }
                if ["AXWebArea", "AXWindow", "AXApplication"].contains(role) { return false }
                if ["AXGroup", "AXDialog", "AXSheet"].contains(role) {
                    let subrole = attr(node, "AXSubrole") as? String
                    let modal = attr(node, "AXModal") as? Bool == true
                    if (modal || subrole != nil || role != "AXGroup"), let rect = geometry(node),
                       coversWindow(role: role, subrole: subrole, modal: modal, rect: rect, window: window) {
                        return true
                    }
                }
                guard let parent = attr(node, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
                node = parent as! AXUIElement
            }
            return nil
        }
        let anchors = sidebar()
        let middle = hit(window.midX, window.midY)
        let center = middle.flatMap(containsDialog)
        if center == true || focused.flatMap(containsDialog) == true {
            return PreviewProbe(visible: true, sidebar: anchors, reason: "dialog")
        }
        var probe = PreviewProbe(visible: center, sidebar: anchors)
        if anchors == .unknown, let corner, let frame = geometry(corner),
           isShell(attr(corner, "AXRole") as? String, frame: frame, window: window) {
            probe.needsWebTree = true
        }
        if debug {
            func describe(_ node: AXUIElement?) -> String {
                guard let node, let role = attr(node, "AXRole") as? String else { return "missing" }
                guard let frame = geometry(node) else { return role }
                return role + "-" + String(Int(frame.width)) + "x" + String(Int(frame.height))
            }
            probe.reason = [describe(focused), describe(corner), describe(middle),
                            describe(hit(window.minX + 48, window.minY + 115)),
                            describe(hit(window.minX + 48, window.maxY - 22))].joined(separator: "/")
        }
        return probe
    }

    // Inspect only control roles, bounds and expanded state in the target app.
    static func measure(pid: pid_t, window: CGRect, width: CGFloat,
                        footer: HubDockOverlays.Footer?) -> CGFloat? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        let x = window.minX + (footer?.anchor(width) ?? width - 37)
        func controls(at y: CGFloat) -> [(AXUIElement, String)] {
            var node: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &node) == .success else { return [] }
            var chain: [(AXUIElement, String)] = []
            for _ in 0..<10 {
                guard let current = node, let role = attr(current, "AXRole") as? String,
                      !["AXWindow", "AXApplication", "AXWebArea"].contains(role) else { break }
                chain.append((current, role))
                guard let parent = attr(current, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                node = (parent as! AXUIElement)
            }
            return chain
        }
        guard let footer else {
            let chain = controls(at: window.minY + 143)
            var button = false
            for (node, role) in chain {
                guard let rect = geometry(node) else { continue }
                if role == "AXButton", (22...100).contains(rect.width), (14...42).contains(rect.height) { button = true }
                if button, ["AXGroup", "AXDialog", "AXPopover"].contains(role),
                   abs(rect.minX-window.minX) < 22, abs(rect.width-width) < 48,
                   (103...141).contains(rect.minY-window.minY), rect.height >= 82 { return 1 }
            }
            return chain.isEmpty ? nil : 0
        }
        let chain = controls(at: window.maxY - 62)
        var candidate: CGFloat?
        for (node, role) in chain {
            guard ["AXMenu", "AXPopover", "AXDialog", "AXHelpTag", "AXToolTip", "AXGroup"].contains(role),
                  let rect = geometry(node),
                  let height = HubDockOverlays.clearance(rect, role: role, window: window, width: width, anchor: x) else { continue }
            if role != "AXGroup" { return height }
            candidate = max(candidate ?? 0, height)
        }
        if let candidate { return candidate }
        for (node, role) in controls(at: window.maxY - 22) where ["AXButton","AXMenuButton","AXPopUpButton"].contains(role) {
            if let expanded = attr(node, "AXExpanded") as? Bool { return expanded ? footer.clearance : 0 }
        }
        return chain.isEmpty ? nil : 0
    }
}
