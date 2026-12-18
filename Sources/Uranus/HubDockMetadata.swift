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
    // Inspect only control roles, bounds and expanded state in the target app.
    static func measure(pid: pid_t, window: CGRect, width: CGFloat,
                        footer: HubDockOverlays.Footer?) -> CGFloat? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        let x = window.minX + (footer?.anchor(width) ?? width - 37)
        func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        func geometry(_ element: AXUIElement) -> CGRect? {
            guard let pos = attr(element, "AXPosition"), let size = attr(element, "AXSize"),
                  CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            guard AXValueGetValue(pos as! AXValue, .cgPoint, &p),
                  AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
            return CGRect(origin: p, size: s)
        }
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
