import SwiftUI
import AppKit

struct UranusPanelView: View {
    @ObservedObject var controller: UranusController
    @Binding var appearanceToken: Int
    @Binding var keyboardSelectedIndex: Int?
    @Binding var isPresented: Bool
    @Binding var route: PanelRoute

    @State private var showTelemetryDrawer: Bool = false
    @State private var showTimeDrawer: Bool = false
    @State private var copiedAlertLog: Bool = false
    @State private var cardsRevealed: Bool = false

    private var telemetryExtraHeight: CGFloat {
        (route == .home && showTelemetryDrawer) ? 90 : 0
    }

    private var timeDrawerExtraHeight: CGFloat {
        (route == .home && showTimeDrawer) ? 104 : 0
    }

    private var alertExtraHeight: CGFloat {
        (route == .home && controller.activeAlert != nil) ? 86 : 0
    }

    private var currentCardHeight: CGFloat {
        UranusTheme.panelBaseHeight + telemetryExtraHeight + timeDrawerExtraHeight + alertExtraHeight
    }

    var body: some View {
        ZStack {
            // Native macOS frosted glass backing (120Hz synced with drawer height)
            Rectangle()
                .fill(.regularMaterial)
                .environment(\.colorScheme, .light)

            // Clean warm-neutral alabaster surface (absorbs stray clicks inside panel)
            UranusTheme.panelFill
                .contentShape(Rectangle())
                .onTapGesture {}

            // Subtle top ambient bloom
            RadialGradient(
                colors: [
                    UranusTheme.indigo.opacity(0.065),
                    UranusTheme.indigo.opacity(0.015),
                    Color.clear
                ],
                center: UnitPoint(x: 0.5, y: -0.10),
                startRadius: 10,
                endRadius: 220
            )
            .allowsHitTesting(false)

            // Main routed content inside locked-size glass shell
            ZStack {
                switch route {
                case .home:
                    homeContent
                        .transition(.opacity.combined(with: .offset(x: -10)))
                case .sessionHub:
                    if isPresented {
                        SessionHubView(back: { route = .home },
                                       dismiss: { controller.onShouldDismissPanel?() })
                    }
                case .settings:
                    UranusSettingsView(controller: controller) {
                        withAnimation(UranusTheme.routeAnimation) {
                            route = .home
                        }
                    }
                    .transition(.opacity.combined(with: .offset(x: 12)))
                case .logs(let agentId):
                    UranusLogsView(controller: controller, initialAgentId: agentId) {
                        withAnimation(UranusTheme.routeAnimation) {
                            route = .home
                        }
                    }
                    .transition(.opacity.combined(with: .offset(x: 12)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: UranusTheme.panelWidth, height: currentCardHeight, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: UranusTheme.panelCornerRadius, style: .continuous))
        // Clean porcelain inner highlight + refined hairline border
        .overlay(
            RoundedRectangle(cornerRadius: UranusTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(UranusTheme.borderInnerHighlight, lineWidth: 1.0)
                .padding(0.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UranusTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(UranusTheme.borderOuter, lineWidth: 0.8)
        )
        .overlay(alignment: .top) {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.clear,
                            UranusTheme.indigo.opacity(0.42),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 128, height: 1.25)
                .padding(.top, 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: UranusTheme.ink.opacity(0.13), radius: 16, x: 0, y: 8)
        .shadow(color: UranusTheme.ink.opacity(0.05), radius: 3, x: 0, y: 1)
        .contentShape(RoundedRectangle(cornerRadius: UranusTheme.panelCornerRadius, style: .continuous))
        .scaleEffect(isPresented ? 1.0 : 0.972, anchor: .top)
        .opacity(isPresented ? 1.0 : 0.0)
        .offset(y: isPresented ? 0 : -4)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: isPresented)
        .animation(UranusTheme.drawerAnimation, value: showTelemetryDrawer)
        .animation(UranusTheme.drawerAnimation, value: showTimeDrawer)
        .animation(UranusTheme.drawerAnimation, value: controller.activeAlert?.id)
        .animation(UranusTheme.routeAnimation, value: route)
        .onChange(of: route) { _, newRoute in
            if newRoute != .home {
                if showTelemetryDrawer { showTelemetryDrawer = false }
                if showTimeDrawer { showTimeDrawer = false }
            }
        }
        .onChange(of: appearanceToken) { _, _ in
            cardsRevealed = false
            copiedAlertLog = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                cardsRevealed = true
            }
        }
        .onAppear {
            cardsRevealed = true
        }
    }

    // MARK: - Home Content

    private var homeContent: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 16)
                .padding(.top, 15)
                .padding(.bottom, 12)

            // Smooth 120Hz clipped expansion for VIRCS telemetry drawer
            VStack(spacing: 0) {
                telemetryDrawer
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .opacity(showTelemetryDrawer ? 1 : 0)
                    .offset(y: showTelemetryDrawer ? 0 : -8)
            }
            .frame(height: showTelemetryDrawer ? 90 : 0, alignment: .bottom)
            .clipped()
            .allowsHitTesting(showTelemetryDrawer)

            // Smooth 120Hz clipped expansion for US Eastern <-> Beijing time converter
            VStack(spacing: 0) {
                usTimeDrawer
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                    .opacity(showTimeDrawer ? 1 : 0)
                    .offset(y: showTimeDrawer ? 0 : -8)
            }
            .frame(height: showTimeDrawer ? 104 : 0, alignment: .bottom)
            .clipped()
            .allowsHitTesting(showTimeDrawer)

            Rectangle()
                .fill(UranusTheme.ink.opacity(0.06))
                .frame(height: 1)
                .padding(.horizontal, 16)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8.5) {
                    ForEach(Array(controller.config.agents.enumerated()), id: \.element.id) { index, agent in
                        let state = controller.states[agent.id] ?? AgentRuntimeState()
                        let isClaudeCard = (agent.id == "claude" || agent.icon == .claude)
                        AgentCardView(
                            agent: agent,
                            index: index,
                            state: state,
                            now: controller.now,
                            isKeyboardSelected: keyboardSelectedIndex == index,
                            isCompanionRunning: isClaudeCard && controller.isClaudeChromeRunning,
                            isCompanionLaunching: isClaudeCard && controller.isClaudeChromeLaunching,
                            resetInfo: isClaudeCard ? controller.activeClaudeResetInfo : nil,
                            onPrimaryClick: { controller.trigger(agent: agent) },
                            onCheckUpdate: { controller.checkForUpdates(agent: agent) },
                            onRelaunch: { controller.relaunch(agent: agent) },
                            onQuit: { controller.quit(agent: agent) },
                            onSessionHub: agent.bundleIdentifiers.contains("com.openai.codex") ? {
                                Haptics.align()
                                route = .sessionHub
                            } : nil,
                            onCompanionClick: isClaudeCard ? { controller.triggerClaudeChrome() } : nil
                        )
                        .opacity(cardsRevealed ? 1 : 0)
                        .offset(y: cardsRevealed ? 0 : 6)
                        .animation(
                            .spring(response: 0.32, dampingFraction: 0.85)
                                .delay(Double(index) * 0.024),
                            value: cardsRevealed
                        )
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 13)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let alert = controller.activeAlert {
                alertCapsule(alert)
                    .padding(.horizontal, 13)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }

            Rectangle()
                .fill(UranusTheme.ink.opacity(0.06))
                .frame(height: 1)
                .padding(.horizontal, 16)

            footerSection
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            UranusPlanetIcon(
                size: 22,
                tint: UranusTheme.indigo,
                isAnimating: controller.isAnyAgentBusy
            )

            VStack(alignment: .leading, spacing: 1.5) {
                Text("URANUS")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .tracking(2.4)
                    .foregroundStyle(UranusTheme.textPrimary)

                Text(statusSummaryText)
                    .font(.system(size: 10.5, weight: controller.statusToast != nil ? .medium : .regular))
                    .foregroundStyle(controller.statusToast != nil ? UranusTheme.textAccent : UranusTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                // US Eastern <-> Beijing time pill (auto EST/EDT)
                Button {
                    Haptics.align()
                    withAnimation(UranusTheme.drawerAnimation) {
                        if showTelemetryDrawer { showTelemetryDrawer = false }
                        showTimeDrawer.toggle()
                    }
                } label: {
                    let abbr = USTimeConverter.nyAbbreviation(at: controller.now)
                    let diff = USTimeConverter.offsetHoursToBeijing(at: controller.now)
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(showTimeDrawer ? UranusTheme.indigo : UranusTheme.textSecondary)
                        Text("\(abbr) +\(diff)h")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(showTimeDrawer ? UranusTheme.textAccent : UranusTheme.textSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(showTimeDrawer ? UranusTheme.indigo.opacity(0.10) : UranusTheme.porcelain)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                showTimeDrawer ? UranusTheme.indigo.opacity(0.32) : UranusTheme.ink.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: UranusTheme.ink.opacity(0.04), radius: 2, x: 0, y: 1)
                }
                .buttonStyle(.plain)
                .help("美东（\(USTimeConverter.dstChineseLabel(at: controller.now))）↔ 北京时间换算（点击展开）")

                Button {
                    Haptics.align()
                    withAnimation(UranusTheme.drawerAnimation) {
                        if showTimeDrawer { showTimeDrawer = false }
                        showTelemetryDrawer.toggle()
                    }
                    if showTelemetryDrawer && controller.telemetry.lastCheckedAt == nil {
                        controller.runDeepTelemetryProbe()
                    }
                } label: {
                    HStack(spacing: 5) {
                        BreathingDot(size: 5, active: controller.telemetry.proxyPortReady)
                        Text("VIRCS")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(
                                controller.telemetry.proxyPortReady
                                    ? UranusTheme.textAccent
                                    : UranusTheme.textSecondary
                            )
                        Image(systemName: showTelemetryDrawer ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(UranusTheme.textTertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(
                                showTelemetryDrawer
                                    ? UranusTheme.indigo.opacity(0.10)
                                    : UranusTheme.porcelain
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                showTelemetryDrawer
                                    ? UranusTheme.indigo.opacity(0.32)
                                    : UranusTheme.ink.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: UranusTheme.ink.opacity(0.04), radius: 2, x: 0, y: 1)
                }
                .buttonStyle(.plain)
                .help("查看 VIRCS 代理遥测与链路测速")
            }
        }
    }

    private var statusSummaryText: String {
        if let toast = controller.statusToast {
            return toast
        }
        let total = controller.config.agents.count
        let online = controller.runningCount
        if controller.isAnyAgentBusy {
            return "正在调度进程..."
        }
        return online == 0 ? "待命 · \(total) 个入口" : "\(online) / \(total) 运行中"
    }

    // MARK: - VIRCS Telemetry Drawer

    private var telemetryDrawer: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 0) {
                telemetryCell(
                    label: "PROXY",
                    value: controller.telemetry.proxyPortReady
                        ? ":\(controller.config.vircsProxyPort)"
                        : "OFFLINE",
                    highlight: controller.telemetry.proxyPortReady
                )
                telemetryDivider
                telemetryCell(
                    label: "EGRESS",
                    value: controller.telemetry.egressLocation ?? "--",
                    highlight: controller.telemetry.egressLocation == "US"
                )
                telemetryDivider
                telemetryCell(
                    label: "GOOGLE",
                    value: controller.telemetry.latencyMs.map { "\($0)ms" }
                        ?? (controller.telemetry.googleHttpCode.map { "HTTP \($0)" } ?? "--"),
                    highlight: controller.telemetry.googleHttpCode == 204
                )
            }

            HStack(spacing: 8) {
                if let note = controller.telemetry.note {
                    Text(note)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("代理监听 \(controller.config.vircsProxyHost):\(controller.config.vircsProxyPort)")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(UranusTheme.textTertiary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if controller.isClaudeChromeLaunching {
                        HStack(spacing: 4) {
                            OrbitalSpinner(size: 10)
                            Text("Chrome")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(UranusTheme.indigo)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(UranusTheme.indigo.opacity(0.10)))
                    } else {
                        MiniPillButton(
                            title: "Chrome",
                            icon: "globe",
                            active: controller.isClaudeChromeRunning
                        ) {
                            controller.triggerClaudeChrome()
                        }
                        .help(controller.isClaudeChromeRunning ? "聚焦美区登录 Chrome（运行中）" : "启动美国家宽登录 Chrome（claude.ai）")
                    }

                    if controller.telemetry.isProbing {
                        OrbitalSpinner(size: 12)
                            .padding(.horizontal, 4)
                    } else {
                        MiniPillButton(title: "测速", icon: "waveform.path.ecg") {
                            controller.runDeepTelemetryProbe()
                        }
                        MiniPillButton(title: "日志", icon: "doc.text") {
                            Haptics.align()
                            withAnimation(UranusTheme.routeAnimation) {
                                route = .logs(agentId: nil)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(UranusTheme.porcelain)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(UranusTheme.indigo.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: UranusTheme.ink.opacity(0.035), radius: 3, x: 0, y: 1)
    }

    private func telemetryCell(label: String, value: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .tracking(1.0)
                .foregroundStyle(UranusTheme.textTertiary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(highlight ? UranusTheme.textAccent : UranusTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var telemetryDivider: some View {
        Rectangle()
            .fill(UranusTheme.ink.opacity(0.07))
            .frame(width: 1, height: 22)
            .padding(.horizontal, 8)
    }

    // MARK: - US Eastern <-> Beijing Time Converter Drawer

    private var usTimeDrawer: some View {
        let now = controller.now
        let abbr = USTimeConverter.nyAbbreviation(at: now)
        let dstLabel = USTimeConverter.dstChineseLabel(at: now)
        let diff = USTimeConverter.offsetHoursToBeijing(at: now)
        let converted = controller.activeClaudeResetInfo
            ?? USTimeConverter.convertToBeijing(controller.claudeResetRawInput, now: now)

        let inputBinding = Binding<String>(
            get: { controller.claudeResetRawInput },
            set: { controller.updateClaudeResetInput($0) }
        )

        return VStack(alignment: .leading, spacing: 8) {
            // Row 1: Live NY vs Beijing clock + DST indicator
            HStack(spacing: 6) {
                Text("纽约 \(USTimeConverter.formattedNYNow(at: now))")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(UranusTheme.textPrimary)

                Text("\(abbr) · \(dstLabel) +\(diff)h")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(UranusTheme.indigo)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(UranusTheme.indigo.opacity(0.09)))

                Spacer()

                Text("北京 \(USTimeConverter.formattedBeijingNow(at: now))")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(UranusTheme.textSecondary)
            }

            // Row 2: Instant input / paste for Claude "Resets at 3:10 AM"
            HStack(spacing: 6) {
                TextField("输入或粘贴，如 Resets at 3:10 AM", text: inputBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(UranusTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(UranusTheme.alabaster)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(UranusTheme.ink.opacity(0.09), lineWidth: 0.75)
                    )

                if !controller.claudeResetRawInput.isEmpty {
                    Button {
                        Haptics.align()
                        controller.clearClaudeResetTime()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(UranusTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空")
                }

                MiniPillButton(title: "粘贴", icon: "doc.on.clipboard") {
                    if let str = NSPasteboard.general.string(forType: .string) {
                        Haptics.align()
                        controller.updateClaudeResetInput(str.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }

            // Row 3: Live converted Beijing date + hour + countdown
            HStack(spacing: 5) {
                if let converted {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(UranusTheme.indigo)
                    Text("下次重置：\(converted.fullChineseLabel)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UranusTheme.textAccent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(converted.countdownText)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .lineLimit(1)
                } else if !controller.claudeResetRawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("未识别时间格式，示例：Resets at 3:10 AM 或 15:10")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(UranusTheme.textTertiary)
                } else {
                    let sample = USTimeConverter.convertToBeijing("3:10 AM", now: now)
                    Text("示例：3:10 AM → 下次重置 \(sample?.fullChineseLabel ?? "今天 16:10")")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(UranusTheme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(UranusTheme.porcelain)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(UranusTheme.indigo.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: UranusTheme.ink.opacity(0.035), radius: 3, x: 0, y: 1)
    }

    // MARK: - Error / Alert Capsule

    private func alertCapsule(_ alert: UranusAlert) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(UranusTheme.indigo)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.displayTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(UranusTheme.textPrimary)
                    Text(alert.summary)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(UranusTheme.subtleFade) {
                        controller.activeAlert = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(UranusTheme.textTertiary)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                if alert.suggestsAccessibilitySettings {
                    MiniPillButton(title: "打开系统设置", icon: "gearshape") {
                        controller.openAccessibilitySettings()
                    }
                } else {
                    MiniPillButton(
                        title: copiedAlertLog ? "已复制" : "复制日志",
                        icon: copiedAlertLog ? "checkmark" : "doc.on.doc"
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(alert.rawLog, forType: .string)
                        Haptics.align()
                        copiedAlertLog = true
                    }

                    MiniPillButton(title: "查看日志", icon: "doc.text") {
                        Haptics.align()
                        withAnimation(UranusTheme.routeAnimation) {
                            route = .logs(agentId: alert.agentId)
                        }
                    }

                    if alert.suggestsSyncConfig {
                        MiniPillButton(title: "同步路由配置", icon: "arrow.triangle.2.circlepath") {
                            controller.runVircsSyncScript()
                        }
                    }
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(UranusTheme.porcelain)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(UranusTheme.indigo.opacity(0.30), lineWidth: 0.9)
        )
        .shadow(color: UranusTheme.indigo.opacity(0.07), radius: 5, x: 0, y: 2)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 10) {
            let allRunning = controller.runningCount == controller.config.agents.count && !controller.config.agents.isEmpty
            FooterActionButton(
                icon: allRunning ? "checkmark.circle" : "play.circle",
                label: allRunning ? "全部就绪" : "全部启动",
                highlighted: false
            ) {
                if !allRunning {
                    controller.launchAllStopped()
                }
            }
            .disabled(allRunning)
            .opacity(allRunning ? 0.45 : 1.0)

            FooterActionButton(
                icon: controller.isLoginItemEnabled ? "power.circle.fill" : "power.circle",
                label: "自启",
                highlighted: controller.isLoginItemEnabled
            ) {
                controller.toggleLoginItem()
            }
            .help(controller.isLoginItemEnabled ? "已开启开机自启，点击关闭" : "点击开启开机自启")

            Spacer()

            FooterIconButton(icon: "arrow.down.circle", tooltip: "一键检查运行中 Agent 更新") {
                controller.checkAllRunningForUpdates()
            }
            .disabled(controller.runningCount == 0)
            .opacity(controller.runningCount == 0 ? 0.35 : 1.0)

            FooterIconButton(icon: "doc.text", tooltip: "查看启动日志") {
                Haptics.align()
                withAnimation(UranusTheme.routeAnimation) {
                    route = .logs(agentId: nil)
                }
            }

            FooterIconButton(icon: "slider.horizontal.3", tooltip: "偏好设置（可视化管理入口与代理）") {
                Haptics.align()
                withAnimation(UranusTheme.routeAnimation) {
                    route = .settings
                }
            }

            FooterIconButton(icon: "power", tooltip: "退出 Uranus（不影响已打开的 Agent）") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

// MARK: - Elevated Porcelain Agent Card

private struct AgentCardView: View {
    let agent: AgentConfig
    let index: Int
    let state: AgentRuntimeState
    let now: Date
    let isKeyboardSelected: Bool
    var isCompanionRunning: Bool = false
    var isCompanionLaunching: Bool = false
    var resetInfo: ConvertedResetTime? = nil
    let onPrimaryClick: () -> Void
    let onCheckUpdate: () -> Void
    let onRelaunch: () -> Void
    let onQuit: () -> Void
    var onSessionHub: (() -> Void)? = nil
    var onCompanionClick: (() -> Void)? = nil

    @State private var isHovered: Bool = false
    @State private var shimmerPhase: CGFloat = -0.4

    private var isHighlighted: Bool {
        isHovered || isKeyboardSelected
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                        .fill(
                            (state.isRunning || isHighlighted || state.phase.isBusy)
                                ? UranusTheme.tileFillActive
                                : UranusTheme.tileFillIdle
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                .strokeBorder(
                                    (state.isRunning || isHighlighted)
                                        ? UranusTheme.indigo.opacity(0.22)
                                        : UranusTheme.ink.opacity(0.05),
                                    lineWidth: 0.7
                                )
                        )

                    AgentEmblemView(
                        kind: agent.icon,
                        color: (state.isRunning || isHighlighted || state.phase.isBusy)
                            ? UranusTheme.indigo
                            : UranusTheme.ink.opacity(0.76),
                        size: 18.5
                    )
                    .scaleEffect(isHighlighted ? 1.05 : 1.0)
                    .animation(UranusTheme.hoverAnimation, value: isHighlighted)
                }
                .frame(width: 37, height: 37)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(agent.name)
                            .font(.system(size: 13.5, weight: .medium))
                            .tracking(-0.15)
                            .foregroundStyle(UranusTheme.textPrimary)
                            .lineLimit(1)

                        if state.isRunning && !state.phase.isBusy {
                            BreathingDot(size: 5, active: true)
                                .padding(.leading, -2)
                        }
                    }

                    Text(subtitleLine)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(
                            state.phase.isBusy
                                ? UranusTheme.textAccent
                                : (state.isRunning ? UranusTheme.indigo.opacity(0.84) : UranusTheme.textSecondary)
                        )
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }

                Spacer(minLength: 6)

                rightAccessory
                    .padding(.trailing, onSessionHub == nil ? 0 : 44)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)

            if state.phase.isBusy {
                GeometryReader { geo in
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.clear,
                                    UranusTheme.indigo.opacity(0.75),
                                    Color.clear
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: geo.size.width * 0.42, height: 1.6)
                        .offset(x: shimmerPhase * geo.size.width)
                }
                .frame(height: 1.6)
                .clipped()
                .onAppear {
                    shimmerPhase = -0.45
                    withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: false)) {
                        shimmerPhase = 1.1
                    }
                }
            }
        }
        .frame(minHeight: 59)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: UranusTheme.cardCornerRadius, style: .continuous)
                    .fill(cardBackgroundColor)
                if isHighlighted {
                    RoundedRectangle(cornerRadius: UranusTheme.cardCornerRadius, style: .continuous)
                        .fill(UranusTheme.indigo.opacity(0.038))
                } else if state.isRunning || state.phase.isBusy {
                    RoundedRectangle(cornerRadius: UranusTheme.cardCornerRadius, style: .continuous)
                        .fill(UranusTheme.indigo.opacity(0.018))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: UranusTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: isHighlighted ? 1.0 : 0.75)
        )
        .shadow(
            color: isHighlighted ? UranusTheme.indigo.opacity(0.11) : UranusTheme.ink.opacity(0.045),
            radius: isHighlighted ? 9 : 2.5,
            x: 0,
            y: isHighlighted ? 3 : 1
        )
        .contentShape(RoundedRectangle(cornerRadius: UranusTheme.cardCornerRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(UranusTheme.hoverAnimation) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onPrimaryClick()
        }
        .overlay(alignment: .trailing) {
            if let onSessionHub {
                Button(action: onSessionHub) {
                    Text("Hub")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(UranusTheme.indigo)
                        .frame(width: 38, height: 24)
                        .background(UranusTheme.tileFillActive, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("打开 Codex 会话树")
                .padding(.trailing, 10)
            }
        }
        .animation(UranusTheme.hoverAnimation, value: state.isRunning)
        .animation(UranusTheme.hoverAnimation, value: state.phase)
    }

    private var subtitleLine: String {
        if let busyText = state.phase.statusLabel {
            return busyText
        }
        if let resetInfo {
            return "重置：\(resetInfo.fullChineseLabel)（\(resetInfo.countdownText)）"
        }
        if state.isRunning {
            if let uptime = state.formattedUptime(now: now) {
                return "\(uptime) · 点击聚焦"
            }
            return "运行中 · 点击聚焦"
        }
        return agent.subtitle
    }

    private var cardBackgroundColor: Color {
        if isHighlighted {
            return UranusTheme.cardFillHover
        }
        if state.isRunning || state.phase.isBusy {
            return UranusTheme.cardFillRunning
        }
        return UranusTheme.cardFillIdle
    }

    private var cardBorderColor: Color {
        if isHighlighted {
            return UranusTheme.borderCardHover
        }
        if state.isRunning || state.phase.isBusy {
            return UranusTheme.borderCardRunning
        }
        return UranusTheme.borderCardIdle
    }

    @ViewBuilder
    private var rightAccessory: some View {
        if state.phase.isBusy {
            OrbitalSpinner(size: 16)
                .padding(.trailing, 3)
        } else if state.isRunning && isHovered {
            HStack(spacing: 5) {
                if let onCompanionClick {
                    companionMicroButton(action: onCompanionClick)
                }
                let verSuffix = state.appVersion.map { "（当前 v\($0)）" } ?? ""
                CardMicroButton(
                    icon: "arrow.down.circle",
                    tooltip: "检查 \(agent.name) 更新\(verSuffix)",
                    action: onCheckUpdate
                )
                CardMicroButton(
                    icon: "arrow.clockwise",
                    tooltip: "安全重启 \(agent.name)（先优雅退出再重拉）",
                    action: onRelaunch
                )
                CardMicroButton(
                    icon: "power",
                    tooltip: "优雅退出 \(agent.name)",
                    action: onQuit
                )
            }
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        } else if state.isRunning {
            Text("聚焦")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(UranusTheme.textAccent)
                .transition(.opacity)
        } else {
            HStack(spacing: 6) {
                if let onCompanionClick, (isHovered || isCompanionLaunching) {
                    companionMicroButton(action: onCompanionClick)
                        .transition(.opacity.combined(with: .scale(scale: 0.90)))
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHighlighted ? UranusTheme.indigo : UranusTheme.textTertiary)
                    .offset(x: isHighlighted ? 2.5 : 0)
                    .animation(UranusTheme.hoverAnimation, value: isHighlighted)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func companionMicroButton(action: @escaping () -> Void) -> some View {
        if isCompanionLaunching {
            ZStack {
                Circle()
                    .fill(UranusTheme.indigo.opacity(0.10))
                OrbitalSpinner(size: 12)
            }
            .frame(width: 24, height: 24)
            .help("正在启动美区登录 Chrome...")
        } else {
            CardMicroButton(
                icon: "globe",
                tooltip: isCompanionRunning
                    ? "聚焦美区登录 Chrome（运行中）"
                    : "启动美国家宽登录 Chrome（claude.ai）",
                active: isCompanionRunning,
                action: action
            )
        }
    }

    // MARK: - Companion Control
}

// MARK: - Micro Controls

private struct CardMicroButton: View {
    let icon: String
    let tooltip: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle((hovered || active) ? UranusTheme.indigo : UranusTheme.textSecondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(
                            hovered
                                ? UranusTheme.indigo.opacity(0.13)
                                : (active ? UranusTheme.indigo.opacity(0.08) : UranusTheme.alabaster)
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            (hovered || active) ? UranusTheme.indigo.opacity(hovered ? 0.42 : 0.28) : UranusTheme.ink.opacity(0.09),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
        .help(tooltip)
    }
}

private struct MiniPillButton: View {
    let title: String
    let icon: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle((hovered || active) ? UranusTheme.indigo : UranusTheme.textPrimary.opacity(0.84))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(
                        hovered
                            ? UranusTheme.indigo.opacity(0.12)
                            : (active ? UranusTheme.indigo.opacity(0.08) : UranusTheme.alabaster)
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        (hovered || active) ? UranusTheme.indigo.opacity(hovered ? 0.38 : 0.26) : UranusTheme.ink.opacity(0.08),
                        lineWidth: 0.7
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
    }
}

private struct FooterActionButton: View {
    let icon: String
    let label: String
    let highlighted: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(
                (highlighted || hovered) ? UranusTheme.indigo : UranusTheme.textSecondary
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovered ? UranusTheme.indigo.opacity(0.09) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
    }
}

private struct FooterIconButton: View {
    let icon: String
    let tooltip: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovered ? UranusTheme.indigo : UranusTheme.textSecondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovered ? UranusTheme.indigo.opacity(0.09) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
        .help(tooltip)
    }
}
