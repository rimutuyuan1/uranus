import SwiftUI
import AppKit

enum PanelRoute: Equatable {
    case home
    case sessionHub
    case settings
    case logs(agentId: String?)
}

// MARK: - In-App Visual Settings View

struct UranusSettingsView: View {
    @ObservedObject var controller: UranusController
    var onBack: () -> Void

    @State private var editingDraft: AgentDraft? = nil
    @State private var isCreatingNew: Bool = false
    @State private var confirmReset: Bool = false

    @State private var proxyHost: String = ""
    @State private var proxyPort: String = ""
    @State private var syncScript: String = ""
    @State private var claudeChromeScript: String = ""
    @State private var vircsSavedFlash: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Navigation header
            HStack(spacing: 8) {
                BackPillButton(action: {
                    if editingDraft != nil {
                        withAnimation(UranusTheme.drawerAnimation) {
                            editingDraft = nil
                            isCreatingNew = false
                        }
                    } else {
                        onBack()
                    }
                })

                Text(editingDraft != nil ? (isCreatingNew ? "新增入口" : "编辑入口") : "偏好设置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UranusTheme.textPrimary)

                Spacer()

                if editingDraft == nil {
                    Button {
                        Haptics.tap()
                        isCreatingNew = true
                        withAnimation(UranusTheme.drawerAnimation) {
                            editingDraft = AgentDraft.newEmpty()
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("新增")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(UranusTheme.porcelain)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(UranusTheme.indigo))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 11)

            Rectangle()
                .fill(UranusTheme.ink.opacity(0.06))
                .frame(height: 1)
                .padding(.horizontal, 16)

            if let draft = editingDraft {
                AgentEditorView(
                    controller: controller,
                    initialDraft: draft,
                    isCreatingNew: isCreatingNew,
                    onCancel: {
                        withAnimation(UranusTheme.routeAnimation) {
                            editingDraft = nil
                            isCreatingNew = false
                        }
                    },
                    onSave: { updated in
                        controller.upsertAgent(updated)
                        withAnimation(UranusTheme.routeAnimation) {
                            editingDraft = nil
                            isCreatingNew = false
                        }
                    },
                    onDelete: { id in
                        controller.deleteAgent(id: id)
                        withAnimation(UranusTheme.routeAnimation) {
                            editingDraft = nil
                            isCreatingNew = false
                        }
                    }
                )
                .id(draft.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        agentsManagementSection
                        vircsSettingsSection
                        maintenanceSection
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            syncVircsFields()
        }
        .animation(UranusTheme.routeAnimation, value: editingDraft != nil)
    }

    // MARK: - Section 1: Agents List

    private var agentsManagementSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionHeader("入口管理 · 点击编辑或调整顺序")

            VStack(spacing: 6) {
                ForEach(Array(controller.config.agents.enumerated()), id: \.element.id) { index, agent in
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(UranusTheme.tileFillIdle)
                            AgentEmblemView(kind: agent.icon, color: UranusTheme.ink.opacity(0.75), size: 15)
                        }
                        .frame(width: 30, height: 30)

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text(agent.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(UranusTheme.textPrimary)
                                    .lineLimit(1)
                                Text(agent.launchType == .script ? "脚本" : "应用")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(UranusTheme.indigo)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule().fill(UranusTheme.indigo.opacity(0.09))
                                    )
                                if let ver = controller.states[agent.id]?.appVersion {
                                    Text("v\(ver)")
                                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                                        .foregroundStyle(UranusTheme.textTertiary)
                                        .lineLimit(1)
                                }
                            }
                            Text(shortDisplayPath(agent.targetPath))
                                .font(.system(size: 10, weight: .regular, design: .monospaced))
                                .foregroundStyle(UranusTheme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 4)

                        // Reorder controls
                        HStack(spacing: 2) {
                            TinyIconControl(icon: "chevron.up", disabled: index == 0) {
                                controller.moveAgent(id: agent.id, offset: -1)
                            }
                            TinyIconControl(icon: "chevron.down", disabled: index == controller.config.agents.count - 1) {
                                controller.moveAgent(id: agent.id, offset: 1)
                            }
                        }

                        Button {
                            Haptics.align()
                            isCreatingNew = false
                            withAnimation(UranusTheme.drawerAnimation) {
                                editingDraft = AgentDraft(from: agent)
                            }
                        } label: {
                            Text("编辑")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(UranusTheme.indigo)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(UranusTheme.indigo.opacity(0.08))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(UranusTheme.porcelain)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(UranusTheme.borderCardIdle, lineWidth: 0.75)
                    )
                }
            }
        }
    }

    // MARK: - Section 2: VIRCS Proxy Settings

    private var vircsSettingsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionHeader("VIRCS 本地代理")

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        fieldLabel("监听地址")
                        TextField("127.0.0.1", text: $proxyHost)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(fieldBackground)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        fieldLabel("端口")
                        TextField("17891", text: $proxyPort)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(fieldBackground)
                            .frame(width: 74)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    fieldLabel("路由同步脚本")
                    HStack(spacing: 6) {
                        TextField("~/.config/vircs-claude/sync-global-tun-config.zsh", text: $syncScript)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(fieldBackground)

                        Button {
                            if let picked = controller.pickTarget(for: .script, currentPath: syncScript) {
                                syncScript = picked.path
                            }
                        } label: {
                            Text("选择…")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(UranusTheme.indigo)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(UranusTheme.indigo.opacity(0.09))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    fieldLabel("美区登录 Chrome 脚本（Claude 伴生入口）")
                    HStack(spacing: 6) {
                        TextField("~/.config/vircs-claude/launch-claude-chrome.zsh", text: $claudeChromeScript)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(fieldBackground)

                        Button {
                            if let picked = controller.pickTarget(for: .script, currentPath: claudeChromeScript) {
                                claudeChromeScript = picked.path
                            }
                        } label: {
                            Text("选择…")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(UranusTheme.indigo)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(UranusTheme.indigo.opacity(0.09))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        let parsedPort = UInt16(proxyPort.trimmingCharacters(in: .whitespaces)) ?? controller.config.vircsProxyPort
                        controller.updateVircsSettings(
                            host: proxyHost,
                            port: parsedPort,
                            syncScript: syncScript,
                            claudeChromeScript: claudeChromeScript
                        )
                        vircsSavedFlash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            vircsSavedFlash = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if vircsSavedFlash {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            Text(vircsSavedFlash ? "已保存" : "保存代理设置")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(vircsSavedFlash ? UranusTheme.indigo : UranusTheme.porcelain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(
                                vircsSavedFlash ? UranusTheme.indigo.opacity(0.12) : UranusTheme.indigo
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(UranusTheme.porcelain)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(UranusTheme.borderCardIdle, lineWidth: 0.75)
            )
        }
    }

    // MARK: - Section 3: Maintenance

    private var maintenanceSection: some View {
        HStack(spacing: 8) {
            Button {
                if confirmReset {
                    controller.resetToDefaultConfig()
                    syncVircsFields()
                    confirmReset = false
                } else {
                    Haptics.tap()
                    confirmReset = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        confirmReset = false
                    }
                }
            } label: {
                Text(confirmReset ? "再次点击确认重置" : "恢复默认配置")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(confirmReset ? UranusTheme.indigo : UranusTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(
                            confirmReset ? UranusTheme.indigo.opacity(0.11) : UranusTheme.ink.opacity(0.05)
                        )
                    )
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                controller.revealConfigInFinder()
            } label: {
                Text("导出 / 定位文件")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(UranusTheme.textTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    // MARK: - Helpers

    private func syncVircsFields() {
        proxyHost = controller.config.vircsProxyHost
        proxyPort = String(controller.config.vircsProxyPort)
        syncScript = controller.config.vircsSyncScript
        claudeChromeScript = controller.config.effectiveClaudeChromeScript
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(UranusTheme.textSecondary)
            .padding(.leading, 2)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(UranusTheme.textSecondary)
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            .fill(UranusTheme.porcelain)
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(UranusTheme.ink.opacity(0.09), lineWidth: 0.75)
            )
    }

    private func shortDisplayPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// Self-contained non-optional editor view (avoids SwiftUI `Binding($optional)` force-unwrap crash during exit transitions).
private struct AgentEditorView: View {
    @ObservedObject var controller: UranusController
    @State private var draft: AgentDraft
    let isCreatingNew: Bool
    let onCancel: () -> Void
    let onSave: (AgentConfig) -> Void
    let onDelete: (String) -> Void

    @State private var confirmDelete: Bool = false

    init(
        controller: UranusController,
        initialDraft: AgentDraft,
        isCreatingNew: Bool,
        onCancel: @escaping () -> Void,
        onSave: @escaping (AgentConfig) -> Void,
        onDelete: @escaping (String) -> Void
    ) {
        self.controller = controller
        _draft = State(initialValue: initialDraft)
        self.isCreatingNew = isCreatingNew
        self.onCancel = onCancel
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 11) {
                    // Launch type segmented picker
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("启动方式")
                        HStack(spacing: 6) {
                            launchTypeSegment(
                                title: "桌面应用 (.app)",
                                selected: draft.launchType == .app
                            ) {
                                draft.launchType = .app
                                draft.requiresVircsProxy = false
                                if draft.subtitle.isEmpty || draft.subtitle == "VIRCS 代理启动" {
                                    draft.subtitle = "原生桌面端"
                                }
                            }
                            launchTypeSegment(
                                title: "启动脚本 (.zsh)",
                                selected: draft.launchType == .script
                            ) {
                                draft.launchType = .script
                                draft.requiresVircsProxy = true
                                if draft.subtitle.isEmpty || draft.subtitle == "原生桌面端" {
                                    draft.subtitle = "VIRCS 代理启动"
                                }
                            }
                        }
                    }

                    // Target picker (native NSOpenPanel!)
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel(draft.launchType == .app ? "目标应用" : "脚本路径")
                        HStack(spacing: 6) {
                            TextField(
                                draft.launchType == .app ? "/Applications/..." : "~/.config/.../launch.zsh",
                                text: $draft.targetPath
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(fieldBackground)

                            Button {
                                if let picked = controller.pickTarget(for: draft.launchType, currentPath: draft.targetPath) {
                                    draft.targetPath = picked.path
                                    if let bid = picked.bundleId, !bid.isEmpty {
                                        draft.bundleIdText = bid
                                    }
                                    if draft.name.trimmingCharacters(in: .whitespaces).isEmpty,
                                       let displayName = picked.displayName {
                                        draft.name = displayName
                                    }
                                    Haptics.align()
                                }
                            } label: {
                                Text(draft.launchType == .app ? "选择应用…" : "选择脚本…")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(UranusTheme.indigo)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(UranusTheme.indigo.opacity(0.10))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Name & subtitle
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            fieldLabel("显示名称")
                            TextField("例如：Cursor / Claude", text: $draft.name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(UranusTheme.textPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(fieldBackground)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            fieldLabel("副标题说明")
                            TextField("原生桌面端", text: $draft.subtitle)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5))
                                .foregroundStyle(UranusTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(fieldBackground)
                        }
                    }

                    // Icon selector
                    VStack(alignment: .leading, spacing: 5) {
                        fieldLabel("几何图标")
                        HStack(spacing: 8) {
                            ForEach(AgentIconKind.allCases, id: \.self) { kind in
                                let active = draft.icon == kind
                                Button {
                                    Haptics.align()
                                    draft.icon = kind
                                } label: {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(active ? UranusTheme.indigo.opacity(0.12) : UranusTheme.porcelain)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .strokeBorder(
                                                        active ? UranusTheme.indigo.opacity(0.55) : UranusTheme.borderCardIdle,
                                                        lineWidth: active ? 1.2 : 0.75
                                                    )
                                            )
                                        AgentEmblemView(
                                            kind: kind,
                                            color: active ? UranusTheme.indigo : UranusTheme.ink.opacity(0.65),
                                            size: 17
                                        )
                                    }
                                    .frame(width: 38, height: 34)
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                        }
                    }

                    // Bundle ID
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("应用识别 ID（选择 .app 时自动识别，用于状态感知与聚焦）")
                        TextField("例如：com.anthropic.claudefordesktop", text: $draft.bundleIdText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(UranusTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(fieldBackground)
                    }

                    // VIRCS proxy dependency toggle
                    if draft.launchType == .script {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("依赖 VIRCS 代理")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(UranusTheme.textPrimary)
                                Text("启动时自动展示代理校验阶段提示")
                                    .font(.system(size: 10))
                                    .foregroundStyle(UranusTheme.textTertiary)
                            }
                            Spacer()
                            Toggle("", isOn: $draft.requiresVircsProxy)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .tint(UranusTheme.indigo)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(UranusTheme.porcelain)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(UranusTheme.borderCardIdle, lineWidth: 0.75)
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(UranusTheme.ink.opacity(0.06))
                .frame(height: 1)
                .padding(.horizontal, 16)

            // Pinned bottom save / delete bar
            HStack(spacing: 8) {
                if !isCreatingNew {
                    Button {
                        if confirmDelete {
                            onDelete(draft.id)
                        } else {
                            Haptics.tap()
                            confirmDelete = true
                        }
                    } label: {
                        Text(confirmDelete ? "确认删除" : "删除")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(confirmDelete ? UranusTheme.indigo : UranusTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                Capsule().fill(
                                    confirmDelete ? UranusTheme.indigo.opacity(0.11) : UranusTheme.ink.opacity(0.05)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                }
                .buttonStyle(.plain)

                let canSave = !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                    && !draft.targetPath.trimmingCharacters(in: .whitespaces).isEmpty

                Button {
                    onSave(draft.toAgentConfig())
                } label: {
                    Text("保存生效")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(UranusTheme.porcelain)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5.5)
                        .background(Capsule().fill(UranusTheme.indigo))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .opacity(canSave ? 1.0 : 0.45)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(UranusTheme.textSecondary)
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            .fill(UranusTheme.porcelain)
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(UranusTheme.ink.opacity(0.09), lineWidth: 0.75)
            )
    }

    private func launchTypeSegment(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.align()
            action()
        }) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? UranusTheme.indigo : UranusTheme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? UranusTheme.indigo.opacity(0.10) : UranusTheme.porcelain)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            selected ? UranusTheme.indigo.opacity(0.38) : UranusTheme.borderCardIdle,
                            lineWidth: selected ? 1.0 : 0.75
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct AgentDraft: Equatable {
    var id: String
    var name: String
    var subtitle: String
    var icon: AgentIconKind
    var launchType: AgentLaunchType
    var targetPath: String
    var bundleIdText: String
    var processPattern: String?
    var requiresVircsProxy: Bool

    init(from agent: AgentConfig) {
        self.id = agent.id
        self.name = agent.name
        self.subtitle = agent.subtitle
        self.icon = agent.icon
        self.launchType = agent.launchType
        self.targetPath = agent.targetPath
        self.bundleIdText = agent.bundleIdentifiers.joined(separator: ", ")
        self.processPattern = agent.processPattern
        self.requiresVircsProxy = agent.requiresVircsProxy
    }

    static func newEmpty() -> AgentDraft {
        AgentDraft(
            from: AgentConfig(
                id: "agent-\(Int(Date().timeIntervalSince1970))",
                name: "",
                subtitle: "原生桌面端",
                icon: .custom,
                launchType: .app,
                targetPath: "",
                bundleIdentifiers: [],
                processPattern: nil,
                requiresVircsProxy: false
            )
        )
    }

    func toAgentConfig() -> AgentConfig {
        let bids = bundleIdText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return AgentConfig(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (launchType == .script ? "脚本启动" : "原生桌面端")
                : subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            launchType: launchType,
            targetPath: targetPath.trimmingCharacters(in: .whitespacesAndNewlines),
            bundleIdentifiers: bids,
            processPattern: processPattern,
            requiresVircsProxy: requiresVircsProxy
        )
    }
}

// MARK: - In-App Log Viewer View

struct UranusLogsView: View {
    @ObservedObject var controller: UranusController
    @State var selectedAgentId: String
    var onBack: () -> Void

    @State private var logContent: String = ""
    @State private var copiedFlash: Bool = false

    init(controller: UranusController, initialAgentId: String?, onBack: @escaping () -> Void) {
        self.controller = controller
        let fallback = controller.config.agents.first(where: { $0.launchType == .script })?.id
            ?? controller.config.agents.first?.id
            ?? "claude"
        _selectedAgentId = State(initialValue: initialAgentId ?? fallback)
        self.onBack = onBack
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                BackPillButton(action: onBack)

                Text("启动日志")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(UranusTheme.textPrimary)

                Spacer()

                Button {
                    refreshLog()
                    Haptics.align()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(UranusTheme.porcelain))
                        .overlay(Circle().strokeBorder(UranusTheme.ink.opacity(0.08), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .help("刷新日志内容")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Agent & companion log tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let logTabs: [(id: String, title: String)] =
                        controller.config.agents.map { ($0.id, $0.name) }
                        + [("claude-chrome", "美区 Chrome")]
                    ForEach(logTabs, id: \.id) { tab in
                        let selected = selectedAgentId == tab.id
                        Button {
                            Haptics.align()
                            selectedAgentId = tab.id
                            refreshLog()
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? UranusTheme.indigo : UranusTheme.textSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule().fill(
                                        selected ? UranusTheme.indigo.opacity(0.11) : UranusTheme.porcelain
                                    )
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        selected ? UranusTheme.indigo.opacity(0.35) : UranusTheme.borderCardIdle,
                                        lineWidth: 0.75
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 10)

            // Scrollable porcelain log pane (fills fixed height cleanly)
            Group {
                if logContent.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 18, weight: .light))
                            .foregroundStyle(UranusTheme.textTertiary)
                        Text("暂无启动记录")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(UranusTheme.textSecondary)
                        Text("通过脚本启动后，代理校验与输出日志会显示在这里")
                            .font(.system(size: 10))
                            .foregroundStyle(UranusTheme.textTertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 18)
                } else {
                    ScrollView([.vertical, .horizontal], showsIndicators: true) {
                        Text(logContent)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(UranusTheme.textPrimary.opacity(0.86))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(11)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(UranusTheme.porcelain)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(UranusTheme.borderCardIdle, lineWidth: 0.75)
            )
            .padding(.horizontal, 14)

            // Bottom log actions
            HStack(spacing: 8) {
                Button {
                    guard !logContent.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(logContent, forType: .string)
                    Haptics.align()
                    copiedFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedFlash = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedFlash ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(copiedFlash ? "已复制" : "复制日志")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(UranusTheme.indigo)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(UranusTheme.indigo.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(logContent.isEmpty)
                .opacity(logContent.isEmpty ? 0.45 : 1.0)

                Button {
                    controller.clearLog(for: selectedAgentId)
                    refreshLog()
                } label: {
                    Text("清空")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(UranusTheme.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(UranusTheme.ink.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .disabled(logContent.isEmpty)
                .opacity(logContent.isEmpty ? 0.45 : 1.0)

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            refreshLog()
        }
    }

    private func refreshLog() {
        copiedFlash = false
        logContent = controller.readLog(for: selectedAgentId)
    }
}

// MARK: - Shared Tiny Controls

private struct BackPillButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button {
            Haptics.align()
            action()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("返回")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(hovered ? UranusTheme.indigo : UranusTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(hovered ? UranusTheme.indigo.opacity(0.09) : UranusTheme.porcelain)
            )
            .overlay(
                Capsule().strokeBorder(UranusTheme.ink.opacity(0.08), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
    }
}

private struct TinyIconControl: View {
    let icon: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovered && !disabled ? UranusTheme.indigo : UranusTheme.textTertiary)
                .frame(width: 19, height: 19)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovered && !disabled ? UranusTheme.indigo.opacity(0.09) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1.0)
        .onHover { h in
            withAnimation(UranusTheme.subtleFade) { hovered = h }
        }
    }
}
