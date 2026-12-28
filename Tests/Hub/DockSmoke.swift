import AppKit
import SQLite3

@main
struct DockSmoke {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = CGRect(x: 96, y: 0, width: 1728, height: 1050)
        var layout = HubDockLayout()
        layout.synchronize(rows: 0)
        let original = layout.frame(window: host, screenHeight: 1050, width: 417)!
        precondition(original == CGRect(x: 99, y: 46, width: 407, height: 804))
        let moved = host.offsetBy(dx: -1580, dy: -170)
        precondition(layout.frame(window: moved, screenHeight: 1050, width: 417) == original.offsetBy(dx: -1580, dy: 170))
        precondition(layout.frame(window: host, screenHeight: 1050, width: 174) == nil)
        let narrow = CGRect(x: 10, y: 20, width: 740, height: 800)
        precondition(layout.frame(window: narrow, screenHeight: 1050, width: 417) == nil)
        let wheel = layout.wheelArea(window: host, width: 417)
        precondition(wheel.contains(CGPoint(x:150,y:182)) && !wheel.contains(CGPoint(x:150,y:122)))
        precondition(!wheel.contains(CGPoint(x:520,y:182)) && !wheel.contains(CGPoint(x:150,y:1027)))
        layout.synchronize(rows: 1)
        precondition(layout.top == 231)
        let manual = layout.resized(.right, delta: CGPoint(x:-20,y:0),width:417,height:1050)
        precondition(manual.inset == 20 && manual.top == layout.top)
        let badge = HubDockLayout.badge(original)
        precondition(badge.origin.y == original.maxY + 4)
        let viewport = CGRect(x: 96, y: 38, width: 1728, height: 1012)
        func covers(_ role: String, _ subrole: String?, _ rect: CGRect, modal: Bool = false) -> Bool {
            HubAccessibility.coversWindow(role: role, subrole: subrole, modal: modal, rect: rect, window: host)
        }
        precondition(covers("AXGroup", "AXApplicationDialog", viewport))
        precondition(covers("AXDialog", nil, host))
        precondition(covers("AXGroup", nil, viewport, modal: true))
        precondition(!covers("AXGroup", nil, host))
        precondition(!covers("AXImage", nil, host))
        precondition(!covers("AXGroup", "AXApplicationDialog", viewport.offsetBy(dx: 1728, dy: 0)))
        precondition(!covers("AXDialog", nil, original))
        precondition(!covers("AXDialog", nil, viewport.insetBy(dx: 180, dy: 100)))
        // Retina screenshot coordinates in logical points, translated to the host.
        let closeButton = CGRect(x: host.maxX - 40, y: host.minY + 8, width: 32, height: 32)
        let download = closeButton.offsetBy(dx: -38, dy: 0)
        let zoom = CGRect(x: host.maxX - 140, y: host.minY + 8, width: 56, height: 32)
        precondition(HubAccessibility.previewToolbar(close: closeButton, download: download, zoom: zoom, window: host))
        precondition(!HubAccessibility.previewToolbar(close: closeButton, download: closeButton, zoom: zoom, window: host))
        precondition(!HubAccessibility.previewToolbar(close: closeButton, download: download,
                                                       zoom: zoom.offsetBy(dx: 0, dy: 80), window: host))
        precondition(!HubAccessibility.previewToolbar(close: closeButton, download: download,
                                                       zoom: download.offsetBy(dx: -38, dy: 0), window: host))
        precondition(HubAccessibility.viewerLabel("Close viewer"))
        precondition(HubAccessibility.viewerLabel("关闭图片预览"))
        precondition(!HubAccessibility.viewerLabel("Close"))
        precondition(!HubAccessibility.viewerLabel("Download image"))
        // A 1728x1050 host returning the same scroll area at every
        // position needs deeper AX access, even after real controls were seen.
        precondition(HubAccessibility.isShell("AXScrollArea", frame: host, window: host))
        precondition(HubAccessibility.isShell("AXWebArea", frame: viewport, window: host))
        precondition(!HubAccessibility.isShell("AXScrollArea", frame: original, window: host))
        precondition(!HubAccessibility.isShell("AXGroup", frame: host, window: host))
        precondition(!HubAccessibility.isShell("AXScrollArea", frame: host.offsetBy(dx: 1728, dy: 0), window: host))
        var preview = HubPreviewState()
        preview.observe(true)
        preview.observe(false)
        precondition(preview.visible)
        preview.observe(true)
        preview.observe(nil)
        precondition(preview.visible)
        preview.observe(true)
        preview.observe(false)
        preview.observe(false)
        precondition(!preview.visible)
        preview.observe(true)
        for _ in 0..<5 { preview.observe(nil) }
        precondition(!preview.visible)

        preview.observe(false, sidebar: .covered)
        precondition(!preview.visible)
        preview.observe(false, sidebar: .controls)
        preview.observe(nil, sidebar: .unknown)
        precondition(!preview.visible)
        preview.observe(false, sidebar: .covered)
        precondition(preview.visible)
        preview.observe(false, sidebar: .controls)
        preview.observe(false, sidebar: .controls)
        precondition(!preview.visible)
        var overlays = HubDockOverlays()
        func step(_ x: CGFloat,_ y: CGFloat,_ release: Bool = false, escape: Bool = false) -> CGFloat {
            overlays.update(point: CGPoint(x:x,y:y), width:417,height:1050,bottom:46,rows:1,total:8,
                            released:release,escape:escape,now:10)
        }
        precondition(step(351,1027) == 40)
        precondition(step(351,1027,true) == 174)
        overlays.observeFooter(216)
        precondition(step(452,981) == 170)
        precondition(step(22,1027,true) == 284)
        precondition(step(80,820) == 284)
        precondition(step(80,820,escape:true) == 0)
        _ = step(120,206,true)
        _ = step(492,415,true)
        precondition(overlays.editing)
        _ = step(30,175,true)
        precondition(overlays.editing)
        _ = step(382,142,true)
        precondition(!overlays.editing)
        precondition(HubDockOverlays.clearance(CGRect(x:318,y:852,width:261,height:156),role:"AXGroup",
                                              window:host,width:417,anchor:447) == 216)
        precondition(HubDockOverlays.clearance(CGRect(x:96,y:411,width:417,height:593),role:"AXGroup",
                                              window:host,width:417,anchor:447) == nil)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let date = DateFormatter()
        date.dateFormat = "yyyy/MM/dd"
        date.locale = Locale(identifier:"en_US_POSIX")
        let logs = root.appendingPathComponent(date.string(from:Date()))
        try FileManager.default.createDirectory(at:logs,withIntermediateDirectories:true)
        let file = logs.appendingPathComponent("codex-desktop-test-300-t0-test.log")
        let id = UUID().uuidString.lowercased()
        let prefix = "2026-12-17T12:00:00.000Z info [electron-message-handler] IAB_LIFECYCLE received browser sidebar owner sync browserTabId=null ownerRoutePath="
        let row = prefix + "/local/" + id + " windowId=1\n"
        try Data(row.utf8).write(to:file)
        var reader = HubRouteReader()
        reader.poll(pid:300,root:root,now:1)
        precondition(reader.selected == id)
        try Data((row+"user text "+row+prefix+"/dots windowId=1").utf8).write(to:file)
        reader.poll(pid:300,root:root,now:2)
        precondition(reader.selected == id)
        try Data((row+"user text "+row+prefix+"/dots windowId=1\n").utf8).write(to:file)
        reader.poll(pid:300,root:root,now:3)
        precondition(reader.selected == nil)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        for (path,hidden) in [("/settings/account",true), ("/settings/general?tab=theme",true),
                              ("/settings",true), ("/settings-help",false), ("/local/"+id,false)] {
            try handle.write(contentsOf:Data((prefix + path + " windowId=1\n").utf8))
            reader.poll(pid:300,root:root,now:4)
            precondition(reader.inSettings == hidden)
        }
        precondition(reader.selected == id)
        let draft = "client-new-thread:" + UUID().uuidString.lowercased()
        func event(_ token: String, _ path: String, _ window: Int = 1) -> String {
            prefix.replacingOccurrences(of: " ownerRoutePath=", with: " conversationId=\(token) originWebContentsId=1 ownerRoutePath=")
                + path + " windowId=\(window)\n"
        }
        let opened = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let sent = event(draft, "/local/" + draft) + event(draft, "/local/" + id)
        let other = event(id, "/local/" + id)
        for (events, expected) in [
            (event(draft, "/") + event(id, "/local/" + id, 2) + sent + other, HubDraft.State.saved(id)),
            (event(draft, "/") + other + sent, .abandoned),
            (event(draft, "/") + event("client-new-thread:" + UUID().uuidString, "/") + sent, .abandoned),
            (event(draft, "/") + event(draft, "/settings") + sent, .abandoned),
            (event(draft, "/").replacingOccurrences(of: "12:00:00", with: "11:59:59") + sent, .waiting),
            (sent, .waiting),
        ] {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(events.utf8))
            var watcher = HubRouteReader(pid: 300, draft: HubDraft(opened: opened))
            watcher.poll(pid: 300, root: root, now: 5)
            precondition(watcher.draft?.state == expected)
        }
        try handle.close()

        let chat = SessionHubDock.NewChat(URL(string: "sessionhub://new/init/zh")!)!
        let components = URLComponents(url: chat.url, resolvingAgainstBaseURL: false)!
        precondition(!chat.groupOnly && components.host == "threads" && components.path == "/new")
        precondition(components.queryItems == [URLQueryItem(name: "prompt", value: "这个 Hub 负责")])
        precondition(SessionHubDock.NewChat(URL(string: "sessionhub://new/group/en")!)!.groupOnly)
        precondition(SessionHubDock.NewChat(URL(string: "sessionhub://new/init/zh?send=1")!) == nil)

        var db: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent(".codex-global-state.sqlite").path, &db) == SQLITE_OK)
        let sql = #"""
        CREATE TABLE settings(key text, value text);
        INSERT INTO settings VALUES ('sidebar-width','417.65');
        INSERT INTO settings VALUES ('sidebar-customization-snapshots-v2','{"[\"a\"]":{"order":["one","two"],"pinOverrides":{"one":true,"two":false}}}');
        """#
        precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
        sqlite3_close(db)
        precondition(HubSidebarPreferences.read(home: root) == HubSidebarPreferences(width:417,pinned:1,total:2))
        let first = HubPipe.acquire(), second = HubPipe.acquire()
        precondition(first === second)
        first.release()
        second.release()
        let panel = HubWindow(badge:false)
        panel.setFrame(original,display:false)
        precondition(panel.isFloatingPanel && panel.canBecomeKey && panel.frame == original)
        panel.close()
        print("Dock geometry, wheel boundaries, menu transitions, route sync, SQLite preferences, shared pipe and NSPanel passed")
    }
}
