import AppKit
import SwiftUI

/// 展示游戏模式的退出预览、白名单和最近一次执行结果。
struct SettingsView: View {
    /// 设置页顶部的导航分区，只用于界面归类，不改变各设置项的执行逻辑。
    private enum SettingsTab: String, CaseIterable, Identifiable {
        /// 进入游戏模式时自动执行的应用、窗口和系统调整选项。
        case gameMode
        /// 屏幕准星和游戏监控浮层选项。
        case display
        /// 应用白名单和登录时启动选项。
        case applications

        /// 分区在导航中的唯一标识。
        var id: String { rawValue }

        /// 分区标题，用于顶部导航和辅助功能朗读。
        var title: String {
            switch self {
            case .gameMode: return "游戏模式"
            case .display: return "显示与监控"
            case .applications: return "应用与启动"
            }
        }

        /// 与分区标题对应的系统符号，帮助快速定位设置分类。
        var symbol: String {
            switch self {
            case .gameMode: return "gamecontroller"
            case .display: return "display"
            case .applications: return "list.bullet"
            }
        }
    }

    /// 由菜单栏控制器持有，窗口重新打开后继续显示已保存的设置和执行状态。
    @ObservedObject var model: GamePrepModel

    /// 读取系统的登录项状态，由开关请求注册或取消注册。
    @ObservedObject var loginItem: LoginItemSettings
    /// 持久化监控样式，并在会话中应用指标选择。
    @ObservedObject var monitor: GameMonitor
    /// 与菜单栏共用准星的显示状态和颜色，设置窗口关闭后仍由应用代理持有。
    @ObservedObject var crosshair: GameCrosshair

    /// 当前显示的设置分区，仅影响界面展示，不改变任何设置值。
    @State private var selectedTab: SettingsTab = .gameMode

    /// 以应用标识判断保留状态，使预览和退出流程使用同一种匹配方式。
    private var allowedIDs: Set<String> {
        Set(model.whitelist.map(\.id))
    }

    /// 根据当前运行列表计算退出预览，勾选白名单后立即更新。
    private var quitCount: Int {
        model.runningApps.filter { !allowedIDs.contains($0.id) }.count
    }

    /// 用顶部导航分区展示设置和执行结果，并固定首次启用按钮的位置。
    var body: some View {
        VStack(spacing: 0) {
            header
            tabPicker
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    tabContent
                }
                .padding(24)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            // 首次启用前默认打开应用名单分区，让用户先核对需要保留的应用。
            if !model.hasConfigured { selectedTab = .applications }
        }
    }

    /// 按当前选中的导航分区展示对应设置，避免所有设置项堆在同一个长页面里。
    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .gameMode:
            appAndWindowSettings
            systemAutomationSettings
            if model.isRunning || model.result != nil {
                executionResult
            }
        case .display:
            crosshairSettings
            GameMonitorSettingsView(monitor: monitor)
        case .applications:
            runningApps
            whitelist
            launchAtLogin
        }
    }

    /// 在标题下方显示三个分区的切换控件，让用户不必长距离滚动查找设置。
    private var tabPicker: some View {
        Picker("设置分区", selection: $selectedTab) {
            ForEach(SettingsTab.allCases) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
    }

    /// 说明菜单栏的执行入口，使用系统符号呼应菜单栏图标。
    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
                .frame(width: 48, height: 48)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("游戏模式")
                    .font(.title2.bold())
                Text(model.isGameModeEnabled ? "游戏模式已开启，右键点击菜单栏手柄可关闭。" : "右键点击菜单栏手柄可开启游戏模式。")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(model.isGameModeEnabled ? "已开启" : "已关闭")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.isGameModeEnabled ? Color.green : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    (model.isGameModeEnabled ? Color.green : Color.secondary).opacity(0.12),
                    in: Capsule()
                )
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .accessibilityElement(children: .combine)
    }

    /// 生成带图标标题和统一内边距的设置卡片，让不同分区里的设置块保持相同的视觉层级。
    /// - Parameters:
    ///   - title: 卡片标题，用于概括这一组设置的用途。
    ///   - symbol: 标题前显示的系统符号名称。
    ///   - content: 卡片内部纵向排列的设置控件。
    /// - Returns: 统一风格的设置分组视图。
    private func settingsCard<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        } label: {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
        }
    }

    /// 在应用与启动分区中提供登录时启动开关，并在系统需要用户处理时给出入口。
    private var launchAtLogin: some View {
        settingsCard(title: "启动", symbol: "power") {
            Toggle("登录时启动", isOn: Binding(
                get: { loginItem.isEnabled },
                set: { loginItem.setEnabled($0) }
            ))
            .toggleStyle(.switch)

            if loginItem.requiresApproval {
                HStack {
                    Text("请在系统设置中允许登录时启动。")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("打开系统设置…") { loginItem.openSystemSettings() }
                        .controlSize(.small)
                }
            }

            if let errorMessage = loginItem.errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 汇总进入游戏模式时对应用和窗口的自动处理偏好，开关绑定和禁用条件保持不变。
    private var appAndWindowSettings: some View {
        settingsCard(title: "应用与窗口", symbol: "rectangle.on.rectangle") {
            Toggle("进入游戏模式时自动打开应用", isOn: Binding(
                get: { model.autoLaunchEnabled },
                set: model.setAutoLaunchEnabled
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)

            HStack(spacing: 10) {
                if let app = model.autoLaunchApp {
                    appLabel(app)
                } else {
                    Text("未选择应用")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("选择应用…") { model.chooseAutoLaunchApp() }
                    .controlSize(.small)
                    .disabled(model.isRunning)
            }

            Text("应用已运行时将唤回到前台，且不会出现在退出列表中。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Toggle("游戏模式自动关闭所有窗口", isOn: Binding(
                get: { model.autoClosesWindows },
                set: model.setAutoClosesWindows
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)

            Text("开启游戏模式时，按下其他应用窗口左上角的关闭按钮关闭所有已打开的窗口，不会退出应用。首次使用需要授予辅助功能权限。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 汇总进入游戏模式时自动调整触控板、输入法、音频和电池上限的偏好，逻辑与原分卡片保持一致。
    private var systemAutomationSettings: some View {
        settingsCard(title: "系统自动调整", symbol: "slider.horizontal.3") {
            Toggle("游戏时使用第 8 档触控板速度", isOn: Binding(
                get: { model.adjustsTrackpadSpeed },
                set: model.setAdjustsTrackpadSpeed
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)
            Text("关闭游戏模式或此开关时，恢复调速前的速度。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.trackpadSettingsError {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("游戏模式自动切换输入法", isOn: Binding(
                get: { model.autoSwitchesInput },
                set: model.setAutoSwitchesInput
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)
            Text("开启游戏模式时切到 ABC，关闭时切回豆包。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.inputSettingsError {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("游戏模式自动调整音频", isOn: Binding(
                get: { model.autoAdjustsAudio },
                set: model.setAutoAdjustsAudio
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)
            Text("开启游戏模式时切换到外接显示器的音频输出并把系统音量调到 50%，退出时静音。关闭后不再自动修改音频输出和音量。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Toggle("游戏模式充电至 100%", isOn: Binding(
                get: { model.chargesToFullInGameMode },
                set: model.setChargesToFullInGameMode
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)
            Text("开启游戏模式时把系统充电上限临时调整为 100%，退出游戏模式立即恢复；到第二天即使游戏模式仍开启，也会恢复到进入前的系统上限。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.batterySettingsError {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 直接开关当前准星，或通过四个常用预设和系统选色器更改本机保存的颜色。
    private var crosshairSettings: some View {
        settingsCard(title: "屏幕准星", symbol: "scope") {
            Toggle("显示屏幕准星", isOn: Binding(get: { crosshair.isEnabled }, set: crosshair.setEnabled))
                .toggleStyle(.switch)
            Toggle("游戏模式自动显示准星", isOn: Binding(
                get: { model.autoEnablesCrosshair },
                set: { enabled in
                    model.setAutoEnablesCrosshair(enabled)
                    if model.isGameModeEnabled { crosshair.setEnabled(enabled) }
                }
            ))
            .toggleStyle(.switch)
            .disabled(model.isRunning)
            HStack(spacing: 8) {
                ColorPicker("颜色", selection: Binding(
                    get: { Color(nsColor: crosshair.color) },
                    set: { crosshair.setColor(NSColor($0)) }
                ), supportsOpacity: false)
                .fixedSize()
                Spacer(minLength: 4)
                Button("白色") { crosshair.setColor(.white) }
                Button("红色") { crosshair.setColor(.red) }
                Button("蓝色") { crosshair.setColor(.blue) }
                Button("绿色") { crosshair.setColor(.green) }
            }
            Text("开启「游戏模式自动显示准星」后，准星会随游戏模式自动显示和收起；也可以在这里单独切换。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 展示符合退出条件的运行中应用，勾选即可将对应应用加入白名单。
    private var runningApps: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.autoClosesWindows
                     ? "勾选要保留的应用。当前有 \(quitCount) 个应用会收到退出请求。开启游戏模式时还会按下窗口左上角关闭按钮，关闭所有已打开的窗口，但不会因此退出应用。"
                     : "勾选要保留的应用。当前有 \(quitCount) 个应用会收到退出请求。")
                    .foregroundStyle(.secondary)

                if model.runningApps.isEmpty {
                    Text("当前没有可清理的应用。")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 16, alignment: .leading),
                            GridItem(.flexible(), spacing: 16, alignment: .leading)
                        ],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(model.runningApps) { app in
                            Toggle(isOn: Binding(
                                get: { allowedIDs.contains(app.id) },
                                set: { model.setAllowed(app, allowed: $0) }
                            )) {
                                appLabel(app)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .disabled(model.isRunning)
        } label: {
            HStack {
                Label("正在运行的应用", systemImage: "list.bullet")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button("刷新") { model.refreshRunningApps() }
                    .controlSize(.small)
                    .disabled(model.isRunning)
            }
        }
    }

    /// 显示所有已保存的应用，包括当前未运行的游戏和启动器。
    private var whitelist: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if model.whitelist.isEmpty {
                    Text("还没有添加应用。可以在上方勾选，或从本机选择应用。")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 16, alignment: .leading),
                            GridItem(.flexible(), spacing: 16, alignment: .leading)
                        ],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(model.whitelist) { app in
                            HStack(spacing: 8) {
                                appLabel(app)
                                Spacer(minLength: 4)
                                Button("移除") { model.setAllowed(app, allowed: false) }
                                    .controlSize(.small)
                                    .accessibilityLabel("从白名单移除\(app.name)")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .disabled(model.isRunning)
        } label: {
            HStack {
                Label("白名单", systemImage: "checkmark.shield")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button("添加应用…") { model.chooseWhitelistApps() }
                    .controlSize(.small)
                    .disabled(model.isRunning)
            }
        }
    }

    /// 在同一位置显示执行进度，以及外屏、系统设置和自动打开应用的各项结果。
    private var executionResult: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                if model.isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在执行游戏模式…")
                    }
                } else if let result = model.result {
                    HStack {
                        Text(result.didExitGameMode == true ? "关闭游戏模式" : "开启游戏模式")
                        Text(result.finishedAt, format: .dateTime.month().day().hour().minute())
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if let trackpad = result.trackpad { stepRow(trackpad) }
                    if let battery = result.battery { stepRow(battery) }
                    stepRow(result.input)
                    if let audio = result.externalAudio { stepRow(audio) }
                    if let display = result.externalDisplay { stepRow(display) }
                    stepRow(result.volume)
                    if let windows = result.windows { stepRow(windows) }
                    if let finder = result.finder { stepRow(finder) }
                    if let autoLaunch = result.autoLaunch { stepRow(autoLaunch) }

                    if result.didExitGameMode != true && result.closed.isEmpty && result.remaining.isEmpty {
                        Text("本次没有需要退出的应用。")
                            .foregroundStyle(.secondary)
                    } else {
                        if !result.closed.isEmpty {
                            appResult(title: "已退出", names: result.closed)
                        }
                        if !result.remaining.isEmpty {
                            appResult(title: "仍在运行", names: result.remaining)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .textSelection(.enabled)
        } label: {
            Label("上次执行结果", systemImage: "checklist")
                .font(.callout.weight(.semibold))
        }
    }

    /// 为菜单栏工具提供退出入口，并在首次查看清理范围后启用右键动作。
    private var footer: some View {
        HStack(spacing: 16) {
            Button("退出工具") { NSApp.terminate(nil) }
                .disabled(model.isRunning)
            Spacer()
            if !model.hasConfigured {
                Text("请先检查哪些应用需要保留。")
                    .foregroundStyle(.secondary)
                Button("启用右键执行") {
                    model.finishSetup()
                    selectedTab = .gameMode
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    /// 用系统应用图标和名称标识应用，长名称截断后仍可悬停查看。
    private func appLabel(_ app: AppEntry) -> some View {
        Label {
            Text(app.name)
                .lineLimit(1)
        } icon: {
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 20, height: 20)
        }
        .help(app.name)
    }

    /// 同时用文字和图标区分成功、失败和跳过，图标颜色只作为补充。
    private func stepRow(_ step: StepResult) -> some View {
        let icon = step.skipped == true ? "minus.circle" : (step.succeeded ? "checkmark.circle" : "exclamationmark.triangle")
        let color = step.skipped == true ? Color.secondary : (step.succeeded ? Color.primary : Color.orange)
        return Label(step.message, systemImage: icon)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 以可以换行的应用名列表展示实际退出或仍在运行的应用。
    private func appResult(title: String, names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.callout.weight(.semibold))
            Text(names.joined(separator: "、"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
