import AppKit
import ApplicationServices
import SwiftUI
import Combine
import QuartzCore

/// Borderless, translucent floating panel that can accept keyboard input without activating the whole app.
final class UranusFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .aqua)
    }
}

/// Top-anchored transparent canvas wrapper so SwiftUI owns 100% of height/shadow animations at 120Hz.
private struct PanelHostContainer: View {
    @ObservedObject var controller: UranusController
    @ObservedObject var uiState: PanelUIState
    var onTapOutside: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    onTapOutside()
                }

            UranusPanelView(
                controller: controller,
                appearanceToken: $uiState.appearanceToken,
                keyboardSelectedIndex: $uiState.keyboardSelectedIndex,
                isPresented: $uiState.isPresented,
                route: $uiState.route
            )
            .padding(.top, UranusTheme.shadowTopPad)
        }
        .frame(
            width: UranusTheme.panelCanvasWidth,
            height: UranusTheme.panelCanvasHeight,
            alignment: .top
        )
    }
}

@MainActor
final class PanelUIState: ObservableObject {
    @Published var appearanceToken: Int = 0
    @Published var keyboardSelectedIndex: Int? = nil
    @Published var isPresented: Bool = false
    @Published var route: PanelRoute = .home
}

@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    private let controller: UranusController
    private let uiState = PanelUIState()
    private var statusItem: NSStatusItem
    private var panel: UranusFloatingPanel?
    private var hostingView: NSHostingView<PanelHostContainer>?

    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    private var iconAnimTimer: Timer?
    private var iconOrbitPhase: CGFloat = 0
    private var isPanelVisible: Bool = false
    private var isClosing: Bool = false
    private var isModalPickerActive: Bool = false

    init(controller: UranusController) {
        self.controller = controller
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        setupStatusButton()
        setupPanel()
        observeBusyStates()

        controller.onShouldDismissPanel = { [weak self] in
            self?.closePanel()
        }
        controller.onModalPickerActiveChanged = { [weak self] active in
            guard let self else { return }
            self.isModalPickerActive = active
            if !active && self.isPanelVisible {
                DispatchQueue.main.async { [weak self] in
                    self?.panel?.orderFrontRegardless()
                    self?.panel?.makeKey()
                }
            }
        }
    }

    private func setupStatusButton() {
        guard let button = statusItem.button else { return }
        button.image = StatusBarIconRenderer.makeTemplateImage(
            orbitPhase: 0,
            showActiveDot: controller.runningCount > 0
        )
        button.imagePosition = .imageOnly
        button.toolTip = "Uranus · AI Agent 入口（左键面板 / 右键菜单）"
        button.target = self
        button.action = #selector(handleStatusBarClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func setupPanel() {
        let initialRect = NSRect(
            x: 0,
            y: 0,
            width: UranusTheme.panelCanvasWidth,
            height: UranusTheme.panelCanvasHeight
        )
        let panel = UranusFloatingPanel(contentRect: initialRect)
        panel.delegate = self

        let rootView = PanelHostContainer(
            controller: controller,
            uiState: uiState
        ) { [weak self] in
            guard let self, !self.isModalPickerActive else { return }
            self.closePanel()
        }
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
    }

    private func observeBusyStates() {
        controller.$states
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusIconAnimation()
            }
            .store(in: &cancellables)

        controller.$isClaudeChromeLaunching
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusIconAnimation()
            }
            .store(in: &cancellables)
    }

    private func updateStatusIconAnimation() {
        if controller.isAnyAgentBusy {
            if iconAnimTimer == nil {
                iconOrbitPhase = 0.2
                let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.iconOrbitPhase += 0.14
                        if self.iconOrbitPhase > .pi * 2 {
                            self.iconOrbitPhase -= .pi * 2
                        }
                        self.statusItem.button?.image = StatusBarIconRenderer.makeTemplateImage(
                            orbitPhase: self.iconOrbitPhase,
                            showActiveDot: true
                        )
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                iconAnimTimer = timer
            }
        } else {
            iconAnimTimer?.invalidate()
            iconAnimTimer = nil
            iconOrbitPhase = 0
            statusItem.button?.image = StatusBarIconRenderer.makeTemplateImage(
                orbitPhase: 0,
                showActiveDot: controller.runningCount > 0
            )
        }
    }

    // MARK: - Status Item Click Handling

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp || (event.modifierFlags.contains(.control) && event.type == .leftMouseUp) {
            if isPanelVisible {
                closePanel()
            }
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    func togglePanel() {
        if isPanelVisible {
            closePanel()
        } else {
            openPanel()
        }
    }

    // MARK: - Open / Close Panel with Fluid Motion

    func openPanel(initialRoute: PanelRoute = .home) {
        guard let panel else { return }
        isClosing = false
        isPanelVisible = true
        uiState.route = initialRoute
        uiState.keyboardSelectedIndex = nil
        uiState.isPresented = false
        uiState.appearanceToken += 1
        controller.panelDidOpen()

        let targetFrame = computePanelFrame()
        panel.alphaValue = 1.0
        panel.setFrame(targetFrame, display: true)
        panel.orderFrontRegardless()
        panel.makeKey()

        // Pure 120Hz SwiftUI spring entrance (scale + fade + gentle drop from menu bar)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPanelVisible else { return }
            self.uiState.isPresented = true
        }

        installEventMonitors()
    }

    func closePanel() {
        guard panel != nil, isPanelVisible, !isClosing else { return }
        isClosing = true
        isPanelVisible = false
        removeEventMonitors()
        controller.panelDidClose()

        uiState.isPresented = false

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.isPanelVisible else { return }
            self.panel?.orderOut(nil)
            self.isClosing = false
        }
    }

    private func computePanelFrame() -> NSRect {
        let visibleCardWidth = UranusTheme.panelWidth
        let canvasWidth = UranusTheme.panelCanvasWidth
        let canvasHeight = UranusTheme.panelCanvasHeight
        let hPad = UranusTheme.shadowHorizontalPad
        let topPad = UranusTheme.shadowTopPad
        let gapBelowMenuBar: CGFloat = 6

        if let button = statusItem.button,
           let buttonWindow = button.window {
            let iconRect = buttonWindow.frame
            let screen = buttonWindow.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            var cardX = iconRect.midX - (visibleCardWidth / 2.0)
            cardX = max(visible.minX + 10, min(cardX, visible.maxX - visibleCardWidth - 10))
            let cardTopY = min(iconRect.minY, visible.maxY) - gapBelowMenuBar

            let windowX = cardX - hPad
            let windowY = (cardTopY + topPad) - canvasHeight
            return NSRect(x: round(windowX), y: round(windowY), width: canvasWidth, height: canvasHeight)
        }

        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: round(visible.maxX - visibleCardWidth - 16 - hPad),
            y: round(visible.maxY - 10 + topPad - canvasHeight),
            width: canvasWidth,
            height: canvasHeight
        )
    }

    // MARK: - Window Delegate & Event Monitors

    func windowDidResignKey(_ notification: Notification) {
        // Intentionally do NOT auto-close when another app activates (e.g. after launching/focusing an agent).
        // Panel dismisses only when the user clicks the status bar icon again, clicks outside, or presses Esc.
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible, !self.isModalPickerActive else { return }
                let clickLocation = NSEvent.mouseLocation
                // Let the status bar button's own click handler toggle the panel cleanly without close+reopen race.
                if let buttonFrame = self.statusItem.button?.window?.frame,
                   buttonFrame.contains(clickLocation) {
                    return
                }
                self.closePanel()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPanelVisible else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func removeEventMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // Never hijack typing when a TextField is focused (e.g. US time converter or Settings).
        if panel?.firstResponder is NSTextView {
            if event.keyCode == 53 {
                panel?.makeFirstResponder(nil)
                return true
            }
            return false
        }

        // When on Settings or Logs subpage, never hijack text input keys; only Esc navigates back.
        if uiState.route != .home {
            if event.keyCode == 53 {
                withAnimation(UranusTheme.drawerAnimation) {
                    uiState.route = .home
                }
                return true
            }
            return false
        }

        let count = controller.config.agents.count
        guard count > 0 else { return false }

        switch event.keyCode {
        case 53: // Esc
            closePanel()
            return true

        case 125: // Down arrow
            let next = ((uiState.keyboardSelectedIndex ?? -1) + 1) % count
            uiState.keyboardSelectedIndex = next
            Haptics.align()
            return true

        case 126: // Up arrow
            let current = uiState.keyboardSelectedIndex ?? 0
            let prev = (current - 1 + count) % count
            uiState.keyboardSelectedIndex = prev
            Haptics.align()
            return true

        case 36, 76: // Return / Enter
            if let idx = uiState.keyboardSelectedIndex, idx < count {
                controller.trigger(agent: controller.config.agents[idx])
                return true
            }
            return false

        default:
            if let chars = event.charactersIgnoringModifiers,
               chars.count == 1,
               let digit = Int(chars),
               digit >= 1 && digit <= count {
                let target = controller.config.agents[digit - 1]
                uiState.keyboardSelectedIndex = digit - 1
                controller.trigger(agent: target)
                return true
            }
            return false
        }
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        controller.refreshRunningStates()
        controller.refreshClaudeChromeState()
        let menu = NSMenu()

        let header = NSMenuItem(title: "Uranus · 天王星", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for (idx, agent) in controller.config.agents.enumerated() {
            let running = controller.states[agent.id]?.isRunning == true
            let prefix = running ? "● " : "○ "
            let suffix = running ? "（聚焦）" : ""
            let item = NSMenuItem(
                title: "\(prefix)\(agent.name)\(suffix)",
                action: #selector(menuTriggerAgent(_:)),
                keyEquivalent: ""
            )
            item.tag = idx
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let hub = NSMenuItem(title: "Session Hub · 会话树", action: #selector(menuOpenHub), keyEquivalent: "")
        hub.target = self
        menu.addItem(hub)
        let dock = SessionHubDock.shared
        let dockItem = NSMenuItem(title: dock.enabled ? "停用 Codex 吸附侧栏" : "启用 Codex 吸附侧栏",
                                  action: #selector(menuToggleDock), keyEquivalent: "")
        dockItem.target = self
        menu.addItem(dockItem)
        if dock.enabled {
            let show = NSMenuItem(title: dock.collapsed ? "显示会话树" : "显示原列表", action: #selector(menuSwitchTree), keyEquivalent: "")
            show.target = self
            menu.addItem(show)
            let pin = NSMenuItem(title: "跨应用置顶侧栏", action: #selector(menuPinDock), keyEquivalent: "")
            pin.target = self
            pin.state = dock.pinned ? .on : .off
            menu.addItem(pin)
            let reset = NSMenuItem(title: "恢复侧栏默认位置", action: #selector(menuResetDock), keyEquivalent: "")
            reset.target = self
            menu.addItem(reset)
            if !AXIsProcessTrusted() {
                let access = NSMenuItem(title: "启用侧栏辅助功能…", action: #selector(menuDockAccess), keyEquivalent: "")
                access.target = self
                menu.addItem(access)
            }
        }

        let chromeRunning = controller.isClaudeChromeRunning
        let chromeItem = NSMenuItem(
            title: chromeRunning ? "● 美区登录 Chrome（聚焦）" : "○ 美区登录 Chrome（Claude）",
            action: #selector(menuTriggerClaudeChrome),
            keyEquivalent: ""
        )
        chromeItem.target = self
        menu.addItem(chromeItem)

        menu.addItem(.separator())

        let launchAll = NSMenuItem(title: "全部启动", action: #selector(menuLaunchAll), keyEquivalent: "")
        launchAll.target = self
        menu.addItem(launchAll)

        let checkUpdates = NSMenuItem(title: "检查运行中 Agent 更新", action: #selector(menuCheckAllUpdates), keyEquivalent: "")
        checkUpdates.target = self
        checkUpdates.isEnabled = controller.runningCount > 0
        menu.addItem(checkUpdates)

        let quitAll = NSMenuItem(title: "退出全部运行中 Agent", action: #selector(menuQuitAll), keyEquivalent: "")
        quitAll.target = self
        quitAll.isEnabled = controller.runningCount > 0
        menu.addItem(quitAll)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "开机自启", action: #selector(menuToggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = controller.isLoginItemEnabled ? .on : .off
        menu.addItem(loginItem)

        let openSettings = NSMenuItem(title: "偏好设置...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        openSettings.target = self
        menu.addItem(openSettings)

        let openLogs = NSMenuItem(title: "查看启动日志...", action: #selector(menuOpenLogs), keyEquivalent: "")
        openLogs.target = self
        menu.addItem(openLogs)

        menu.addItem(.separator())

        let quitUranus = NSMenuItem(title: "退出 Uranus", action: #selector(menuQuitUranus), keyEquivalent: "q")
        quitUranus.target = self
        menu.addItem(quitUranus)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTriggerAgent(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < controller.config.agents.count else { return }
        controller.trigger(agent: controller.config.agents[idx])
    }

    @objc private func menuTriggerClaudeChrome() {
        controller.triggerClaudeChrome()
    }

    @objc private func menuLaunchAll() {
        controller.launchAllStopped()
    }

    @objc private func menuCheckAllUpdates() {
        controller.checkAllRunningForUpdates()
    }

    @objc private func menuQuitAll() {
        controller.quitAllRunning()
    }

    @objc private func menuToggleLoginItem() {
        controller.toggleLoginItem()
    }

    @objc private func menuOpenHub() {
        openPanel(initialRoute: .sessionHub)
    }

    @objc private func menuToggleDock() { SessionHubDock.shared.toggle() }
    @objc private func menuSwitchTree() { SessionHubDock.shared.switchTree() }
    @objc private func menuPinDock() { SessionHubDock.shared.togglePin() }
    @objc private func menuResetDock() { SessionHubDock.shared.resetLayout() }
    @objc private func menuDockAccess() { SessionHubDock.shared.requestAccess() }

    @objc private func menuOpenSettings() {
        openPanel(initialRoute: .settings)
    }

    @objc private func menuOpenLogs() {
        openPanel(initialRoute: .logs(agentId: nil))
    }

    @objc private func menuQuitUranus() {
        NSApplication.shared.terminate(nil)
    }
}
