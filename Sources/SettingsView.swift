import AppKit
import SwiftUI

/// 展示游戏模式的退出预览、白名单和最近一次执行结果。
struct SettingsView: View {
    /// 由菜单栏控制器持有，窗口重新打开后继续显示已保存的设置和执行状态。
    @ObservedObject var model: GamePrepModel

    /// 读取系统的登录项状态，由开关请求注册或取消注册。
    @ObservedObject var loginItem: LoginItemSettings
    /// 持久化监控样式，并在会话中应用指标选择。
    @ObservedObject var monitor: GameMonitor
    /// 与菜单栏共用准星的显示状态和颜色，设置窗口关闭后仍由应用代理持有。
    @ObservedObject var crosshair: GameCrosshair

    /// 以应用标识判断保留状态，使预览和退出流程使用同一种匹配方式。
    private var allowedIDs: Set<String> {
        Set(model.whitelist.map(\.id))
    }

    /// 根据当前运行列表计算退出预览，勾选白名单后立即更新。
    private var quitCount: Int {
        model.runningApps.filter { !allowedIDs.contains($0.id) }.count
    }

    /// 让设置和执行结果共用一个可滚动的窗口，并固定首次启用按钮的位置。
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    launchAtLogin
                    trackpadSettings
                    inputMethodSettings
                    audioSettings
                    batterySettings
                    autoLaunchSettings
                    windowSettings
                    crosshairSettings
                    GameMonitorSettingsView(monitor: monitor)
                    if model.isRunning || model.result != nil {
                        executionResult
                    }
                    runningApps
                    whitelist
                }
                .padding(24)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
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
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .accessibilityElement(children: .combine)
    }

    /// 在设置顶部显示登录时启动的开关，并在系统需要用户处理时提供入口。
    private var launchAtLogin: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 设置游戏期间的固定触控板速度；系统切换进行时暂时禁用开关，以免交错修改原速备份。
    private var trackpadSettings: some View {
        GroupBox("触控板") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("游戏时使用第 8 档速度", isOn: Binding(
                    get: { model.adjustsTrackpadSpeed },
                    set: model.setAdjustsTrackpadSpeed
                ))
                .toggleStyle(.switch)
                .disabled(model.isRunning)
                Text("关闭游戏模式或此开关时，恢复调速前的速度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.trackpadSettingsError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 控制游戏模式是否自动在 ABC 与豆包输入法之间切换；游戏中修改会立即生效。
    private var inputMethodSettings: some View {
        GroupBox("输入法") {
            VStack(alignment: .leading, spacing: 8) {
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
                    Text(error).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 控制游戏模式是否自动切换音频输出、调整音量并在退出时静音。
    private var audioSettings: some View {
        GroupBox("音频") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("游戏模式自动调整音频", isOn: Binding(
                    get: { model.autoAdjustsAudio },
                    set: model.setAutoAdjustsAudio
                ))
                .toggleStyle(.switch)
                .disabled(model.isRunning)
                Text("开启游戏模式时切换到外接显示器的音频输出并把系统音量调到 50%，退出时静音。关闭后不再自动修改音频输出和音量。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 控制游戏模式期间是否临时把系统充电上限提高到 100%，退出游戏模式或跨天后恢复原值。
    private var batterySettings: some View {
        GroupBox("电池") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("游戏模式充电至 100%", isOn: Binding(
                    get: { model.chargesToFullInGameMode },
                    set: model.setChargesToFullInGameMode
                ))
                .toggleStyle(.switch)
                .disabled(model.isRunning)
                Text("开启游戏模式时把系统充电上限临时调整为 100%，退出游戏模式立即恢复；到第二天即使游戏模式仍开启，也会恢复到进入前的系统上限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.batterySettingsError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 选择进入游戏模式时自动打开的应用，默认沿用 CrossOver。
    private var autoLaunchSettings: some View {
        GroupBox("自动打开应用") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("进入游戏模式时自动打开", isOn: Binding(
                    get: { model.autoLaunchEnabled },
                    set: model.setAutoLaunchEnabled
                ))
                .toggleStyle(.switch)
                .disabled(model.isRunning)
                HStack {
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 控制进入游戏模式时是否自动按下窗口左上角关闭按钮，关闭所有已打开的窗口。
    private var windowSettings: some View {
        GroupBox("窗口") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("游戏模式自动关闭所有窗口", isOn: Binding(
                    get: { model.autoClosesWindows },
                    set: model.setAutoClosesWindows
                ))
                .toggleStyle(.switch)
                .disabled(model.isRunning)
                Text("开启游戏模式时，按下其他应用窗口左上角的关闭按钮关闭所有已打开的窗口，不会退出应用。首次使用需要授予辅助功能权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// 直接开关当前准星，或通过四个常用预设和系统选色器更改本机保存的颜色。
    private var crosshairSettings: some View {
        GroupBox("屏幕准星") {
            VStack(alignment: .leading, spacing: 10) {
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
                    Button("白色") { crosshair.setColor(.white) }
                    Button("红色") { crosshair.setColor(.red) }
                    Button("蓝色") { crosshair.setColor(.blue) }
                    Button("绿色") { crosshair.setColor(.green) }
                }
                Text("开启「游戏模式自动显示准星」后，准星会随游戏模式自动显示和收起；也可以在这里单独切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .disabled(model.isRunning)
        } label: {
            HStack {
                Text("正在运行的应用")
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
                    ForEach(model.whitelist) { app in
                        HStack {
                            appLabel(app)
                            Spacer()
                            Button("移除") { model.setAllowed(app, allowed: false) }
                                .controlSize(.small)
                                .accessibilityLabel("从白名单移除\(app.name)")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .disabled(model.isRunning)
        } label: {
            HStack {
                Text("白名单")
                Spacer()
                Button("添加应用…") { model.chooseWhitelistApps() }
                    .controlSize(.small)
                    .disabled(model.isRunning)
            }
        }
    }

    /// 在同一位置显示执行进度，以及外屏、系统设置和自动打开应用的各项结果。
    private var executionResult: some View {
        GroupBox("上次执行结果") {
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
                Button("启用右键执行") { model.finishSetup() }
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
