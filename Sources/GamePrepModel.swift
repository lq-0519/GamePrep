import AppKit
import Combine
import UniformTypeIdentifiers

/// 设置页使用的应用信息。应用标识用于匹配白名单，路径用于重新加载图标。
struct AppEntry: Identifiable {
    /// macOS 应用包标识，也是白名单和运行列表的匹配键。
    let id: String
    /// 设置窗口中显示的应用名称。
    let name: String
    /// 设置窗口中显示的应用图标，找不到原应用时使用系统应用图标。
    let icon: NSImage
    /// 添加时记录的应用包路径，用于无法按应用标识找到安装位置的情况。
    fileprivate let path: String?
}

/// 开启游戏模式前二次确认弹窗展示的应用集合。
struct GameModeConfirmationPreview {
    /// 确认后会被彻底退出的应用，即不在白名单中的运行应用。
    let quitApps: [AppEntry]
    /// 确认后只会关闭窗口、不会退出的应用，即保留运行但需要关闭窗口的应用。
    let windowApps: [AppEntry]
    /// 本次开启游戏模式是否会执行关闭所有窗口的操作。
    let closesWindows: Bool
}

/// 保存一次点击的实际结果，应用退出状态以本次检查结束时为准。
struct RunResult: Codable {
    /// 各项准备动作完成并检查退出状态的时间。
    let finishedAt: Date
    /// 所有目标实例均已退出的应用名称。
    let closed: [String]
    /// 检查时至少还有一个实例未退出的应用名称。
    let remaining: [String]
    /// 系统输入法切换和回读的结果。
    let input: StepResult
    /// 系统输出音量设置和回读的结果。
    let volume: StepResult
    /// 访达窗口关闭后的回读结果，旧版记录中没有这一项。
    let finder: StepResult?
    /// 关闭其他应用窗口后的回读结果，旧版记录中没有这一项。
    let windows: StepResult?
    /// 外接显示器的媒体输出切换结果；没有选中外屏时由显示步骤说明原因。
    let externalAudio: StepResult?
    /// 外屏检测及 2560 × 1440 HiDPI 切换的结果，旧版记录中没有这一项。
    let externalDisplay: StepResult?
    /// 打开或唤回自动启动应用的结果，旧版记录沿用 crossOver 键。
    let autoLaunch: StepResult?
    /// 本次是否为关闭操作。旧版记录缺省，按开启游戏模式展示。
    let didExitGameMode: Bool?
    /// 设置第 8 档或恢复原速度的实际结果，旧版记录缺省。
    let trackpad: StepResult?
    /// 游戏模式期间临时调整和恢复充电上限的结果，旧版记录缺省。
    let battery: StepResult?

    /// 持久化字段沿用旧键名，保证升级后仍能读取上次执行记录。
    private enum CodingKeys: String, CodingKey {
        case finishedAt, closed, remaining, input, volume, finder, windows
        case externalAudio, externalDisplay, didExitGameMode, trackpad, battery
        case autoLaunch = "crossOver"
    }
}

/// 协调白名单、当前运行应用和游戏模式。所有工作区访问都在主线程进行。
@MainActor
final class GamePrepModel: ObservableObject {
    /// 保存在本机的白名单记录。图标按需从应用包加载。
    private struct SavedApp: Codable {
        /// 即使应用移到其他目录也可用于识别应用。
        let id: String
        /// 应用暂时不可访问时仍可展示的名称。
        let name: String
        /// 供系统无法按标识定位应用时尝试的原始路径。
        let path: String?
    }

    /// 设置页中可供选择的普通桌面应用，包含隐藏和最小化的应用。
    @Published private(set) var runningApps: [AppEntry] = []
    /// 已保存的白名单，包含本次尚未启动的应用。
    @Published private(set) var whitelist: [AppEntry] = []
    /// 最近一次完整执行的结果，重新打开工具后仍可查看。
    @Published private(set) var result: RunResult?
    /// 系统操作进行时冻结白名单，菜单栏等当前操作结束后再处理新的目标状态。
    @Published private(set) var isRunning = false
    /// 游戏会话是否已开启，重启工具后仍能用下一次右键恢复原速度。
    @Published private(set) var isGameModeEnabled: Bool
    /// 控制游戏模式是否接管触控板速度。升级前没有此偏好时沿用自动调速。
    @Published private(set) var adjustsTrackpadSpeed: Bool
    /// 游戏中手动切换调速失败时，在开关旁显示系统回读的错误。
    @Published private(set) var trackpadSettingsError: String?
    /// 控制游戏模式是否自动在 ABC 与豆包输入法之间切换。升级前没有此偏好时沿用自动切换。
    @Published private(set) var autoSwitchesInput: Bool
    /// 游戏中手动切换输入法开关失败时，在开关旁显示系统回读的错误。
    @Published private(set) var inputSettingsError: String?
    /// 控制进入游戏模式时是否自动打开所选应用。升级前没有此偏好时沿用自动打开。
    @Published private(set) var autoLaunchEnabled: Bool
    /// 进入游戏模式时自动打开的应用。未选择时为 nil。
    @Published private(set) var autoLaunchApp: AppEntry?
    /// 控制进入游戏模式时是否自动显示准星。升级前没有此偏好时沿用自动显示。
    @Published private(set) var autoEnablesCrosshair: Bool
    /// 控制进入游戏模式时是否自动关闭所有已打开的窗口。升级前没有此偏好时默认开启。
    @Published private(set) var autoClosesWindows: Bool
    /// 控制游戏模式期间是否临时把系统充电上限提高到 100%。升级前没有此偏好时默认开启。
    @Published private(set) var chargesToFullInGameMode: Bool
    /// 充电上限调整或恢复失败时显示在设置开关旁的错误说明。
    @Published private(set) var batterySettingsError: String?
    /// 控制游戏模式是否自动切换音频输出并调整系统音量。升级前没有此偏好时默认开启。
    @Published private(set) var autoAdjustsAudio: Bool
    /// 首次核对白名单后才允许执行，避免安装后第一次点击误退应用。
    @Published private(set) var hasConfigured: Bool

    /// 存储用户配置及上次结果的本机应用偏好设置。
    private let defaults = UserDefaults.standard
    /// 提供运行应用列表、应用定位及图标的 macOS 工作区。
    private let workspace = NSWorkspace.shared
    /// 旧版本固定的自动启动应用标识，作为升级后的默认选择。
    private static let crossOverBundleID = "com.codeweavers.CrossOver"
    /// 白名单记录数组对应的偏好设置键。
    private let whitelistKey = "gamePrepWhitelist"
    /// 是否已查看首次设置对应的偏好设置键。
    private let setupKey = "gamePrepSetupComplete"
    /// 上次执行结果对应的偏好设置键。
    private let resultKey = "gamePrepLastResult"
    /// 持久化独立的游戏模式开关，使手动调整准星或监控不影响下一次右键的方向。
    private let gameModeKey = "gamePrepModeEnabled"
    /// 保存用户对触控板自动调速的选择，与游戏模式的会话状态独立。
    private let adjustTrackpadKey = "gamePrepAdjustsTrackpadSpeed"
    /// 保存用户对自动切换输入法的选择。
    private let autoSwitchInputKey = "gamePrepAutoSwitchesInput"
    /// 保存用户对进入游戏模式自动打开应用的选择。
    private let autoLaunchEnabledKey = "gamePrepAutoLaunchEnabled"
    /// 保存用户选择的自动打开应用信息。
    private let autoLaunchAppKey = "gamePrepAutoLaunchApp"
    /// 保存用户对进入游戏模式自动显示准星的选择。
    private let autoEnableCrosshairKey = "gamePrepAutoEnablesCrosshair"
    /// 保存用户对进入游戏模式自动关闭所有窗口的选择。
    private let autoCloseWindowsKey = "gamePrepAutoClosesWindows"
    /// 保存用户对游戏模式充电至 100% 的选择。
    private let chargeToFullKey = "gamePrepChargesToFullInGameMode"
    /// 保存用户对游戏模式自动调整音频的选择。
    private let autoAdjustAudioKey = "gamePrepAutoAdjustsAudio"
    /// 保存游戏模式开启时所在本地日期的偏好设置键，格式为 yyyy-MM-dd，用于判断是否已经跨天。
    private let gameModeStartDayKey = "gamePrepGameModeStartDay"
    /// 预约下一次充电上限恢复的一次性定时器，没有待恢复记录时保持为 nil。
    private var batteryRestoreTimer: Timer?
    /// 监听系统唤醒、屏幕唤醒和会话恢复的通知，用于恢复充电上限并关闭跨天残留的游戏模式。
    private var resumeObservers: [NSObjectProtocol] = []

    /// 读取本机白名单及上次结果，等设置页打开后再刷新运行列表。
    init() {
        hasConfigured = defaults.bool(forKey: setupKey)
        isGameModeEnabled = defaults.bool(forKey: gameModeKey)
        adjustsTrackpadSpeed = defaults.object(forKey: adjustTrackpadKey) as? Bool ?? true
        autoSwitchesInput = defaults.object(forKey: autoSwitchInputKey) as? Bool ?? true
        autoLaunchEnabled = defaults.object(forKey: autoLaunchEnabledKey) as? Bool ?? true
        autoLaunchApp = nil
        autoEnablesCrosshair = defaults.object(forKey: autoEnableCrosshairKey) as? Bool ?? true
        autoClosesWindows = defaults.object(forKey: autoCloseWindowsKey) as? Bool ?? true
        chargesToFullInGameMode = defaults.object(forKey: chargeToFullKey) as? Bool ?? true
        batterySettingsError = nil
        autoAdjustsAudio = defaults.object(forKey: autoAdjustAudioKey) as? Bool ?? true
        if let data = defaults.data(forKey: whitelistKey),
           let saved = try? JSONDecoder().decode([SavedApp].self, from: data) {
            whitelist = Self.sorted(saved.map(makeEntry))
        }
        if let data = defaults.data(forKey: resultKey) {
            result = try? JSONDecoder().decode(RunResult.self, from: data)
        }
        if let data = defaults.data(forKey: autoLaunchAppKey),
           let saved = try? JSONDecoder().decode(SavedApp.self, from: data) {
            autoLaunchApp = makeEntry(saved)
        } else {
            // 旧版本固定打开 CrossOver，首次升级后保留同样的默认行为。
            autoLaunchApp = makeEntry(SavedApp(id: Self.crossOverBundleID, name: "CrossOver", path: nil))
        }
        // 升级后缺少开启日期时先补记，避免把旧版本留下的会话误判成今天开启。
        if isGameModeEnabled { _ = gameModeStartDay() }
        if let step = GameBattery.restoreIfNeeded(gameModeEnabled: isGameModeEnabled) {
            recordBatteryResult(step)
        }
        startResumeMonitor()
        scheduleBatteryRestoreTimer()
    }

    /// 判断当前是否需要在本次启动或唤醒时因跨天自动关闭游戏模式。
    /// 只有已经完成设置、游戏模式仍开启、没有系统操作正在执行且开启日期早于今天时才返回 true。
    var shouldAutoDisableGameModeForNewDay: Bool {
        guard hasConfigured, isGameModeEnabled, !isRunning else { return false }
        let startDay = defaults.string(forKey: gameModeStartDayKey) ?? gameModeStartDay()
        return startDay != LocalDayKey.make()
    }

    /// 新一天首次使用电脑时自动关闭前一天遗留的游戏模式，按正常退出流程恢复触控板、输入法、音频和充电上限。
    /// - Returns: 实际执行了自动关闭流程时返回 true，游戏模式已关闭或仍在当天时返回 false。
    @discardableResult
    func autoDisableGameModeForNewDayIfNeeded() async -> Bool {
        guard shouldAutoDisableGameModeForNewDay else { return false }
        await setGameModeEnabled(false)
        return true
    }

    /// 注册系统唤醒、屏幕唤醒和会话恢复通知，仅在这些事件发生时按需检查，不增加常驻定时器或轮询。
    private func startResumeMonitor() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in names {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.handleSystemResumed() }
            }
            resumeObservers.append(observer)
        }
    }

    /// 处理系统唤醒、屏幕唤醒或会话恢复后的补偿动作：先按需关闭跨天游戏模式，再检查充电上限是否需要恢复。
    private func handleSystemResumed() async {
        await autoDisableGameModeForNewDayIfNeeded()
        restoreBatteryLimitIfNeeded()
    }

    /// 读取当前游戏模式会话的开启日期；升级后缺少记录时按上次进入结果补记，无法判断时记为今天。
    /// - Returns: 当前游戏模式会话对应的本地日期键，格式为 yyyy-MM-dd。
    private func gameModeStartDay() -> String {
        if let saved = defaults.string(forKey: gameModeStartDayKey) { return saved }
        let fallbackDate: Date
        if let result, result.didExitGameMode != true {
            fallbackDate = result.finishedAt
        } else {
            fallbackDate = Date()
        }
        let key = LocalDayKey.make(for: fallbackDate)
        defaults.set(key, forKey: gameModeStartDayKey)
        return key
    }

    /// 仅在存在待恢复快照时预约下一次恢复的一次性定时器，平时不保留周期性定时器。
    private func scheduleBatteryRestoreTimer() {
        batteryRestoreTimer?.invalidate()
        batteryRestoreTimer = nil
        guard let deadline = GameBattery.nextRestoreDate() else { return }
        // 退出游戏模式后恢复失败时尽快重试，正常跨天恢复则精确预约到本地零点。
        let fireDate = (!isGameModeEnabled && deadline > Date()) ? Date().addingTimeInterval(300) : deadline
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.restoreBatteryLimitIfNeeded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        batteryRestoreTimer = timer
    }

    /// 检查并执行到期的充电上限恢复；第二天即使游戏模式仍开启，也会恢复到进入前的系统上限。
    private func restoreBatteryLimitIfNeeded() {
        if let step = GameBattery.restoreIfNeeded(gameModeEnabled: isGameModeEnabled) {
            recordBatteryResult(step)
        } else {
            scheduleBatteryRestoreTimer()
        }
    }

    /// 记录充电上限操作结果，失败时把系统错误显示在设置开关下方。
    /// - Parameter step: 本次充电上限操作的结果。
    private func recordBatteryResult(_ step: StepResult) {
        if step.succeeded || step.skipped == true {
            batterySettingsError = nil
        } else {
            batterySettingsError = step.message
        }
        scheduleBatteryRestoreTimer()
    }

    /// 从系统获得最新应用列表。相同应用标识在设置中只显示一行。
    func refreshRunningApps() {
        var seen = Set<String>()
        runningApps = Self.sorted(eligibleApplications().compactMap { app in
            guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return AppEntry(
                id: id,
                name: app.localizedName ?? id,
                icon: app.icon ?? workspace.icon(for: .applicationBundle),
                path: app.bundleURL?.path
            )
        })
    }

    /// 生成开启游戏模式二次确认的应用预览，分类口径与实际执行流程保持一致。
    /// - Returns: 即将彻底退出的应用，以及只会关闭窗口、不会退出的应用。
    func makeGameModeConfirmationPreview() -> GameModeConfirmationPreview {
        let allowedIDs = Set(whitelist.map(\.id))
        var quitSeen = Set<String>()
        let quitApps = Self.sorted(eligibleApplications().compactMap { app -> AppEntry? in
            guard let id = app.bundleIdentifier, !allowedIDs.contains(id), quitSeen.insert(id).inserted else { return nil }
            return AppEntry(
                id: id,
                name: app.localizedName ?? id,
                icon: app.icon ?? workspace.icon(for: .applicationBundle),
                path: app.bundleURL?.path
            )
        })
        let quitIDs = Set(quitApps.map(\.id))
        var windowApps = [AppEntry]()
        if autoClosesWindows {
            let windowPIDs = SystemControls.processIdentifiersWithOpenWindows()
            var windowSeen = Set<String>()
            windowApps = Self.sorted(windowClosingApplications().compactMap { app -> AppEntry? in
                guard let id = app.bundleIdentifier,
                      !quitIDs.contains(id),
                      windowPIDs.contains(app.processIdentifier),
                      windowSeen.insert(id).inserted else { return nil }
                return AppEntry(
                    id: id,
                    name: app.localizedName ?? id,
                    icon: app.icon ?? workspace.icon(for: .applicationBundle),
                    path: app.bundleURL?.path
                )
            })
        }
        return GameModeConfirmationPreview(
            quitApps: quitApps,
            windowApps: windowApps,
            closesWindows: autoClosesWindows
        )
    }

    /// 修改指定应用的白名单状态，并立即写入本机设置。
    func setAllowed(_ app: AppEntry, allowed: Bool) {
        guard !isRunning else { return }
        whitelist.removeAll { $0.id == app.id }
        if allowed { whitelist.append(app) }
        saveWhitelist()
    }

    /// 从磁盘选取尚未运行的应用，允许一次添加多个应用包。
    func chooseWhitelistApps() {
        guard !isRunning else { return }
        let panel = NSOpenPanel()
        panel.title = "添加到游戏模式白名单"
        panel.prompt = "添加"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, !isRunning else { return }

        var entries = whitelist
        var added = Set(entries.map(\.id))
        var unreadable = [String]()
        for url in panel.urls {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty else {
                unreadable.append(url.deletingPathExtension().lastPathComponent)
                continue
            }
            guard added.insert(id).inserted else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            entries.append(AppEntry(id: id, name: name, icon: workspace.icon(forFile: url.path), path: url.path))
        }
        whitelist = entries
        saveWhitelist()

        if !unreadable.isEmpty {
            let alert = NSAlert()
            alert.messageText = "部分应用无法添加"
            alert.informativeText = "无法读取应用标识：\(unreadable.joined(separator: "、"))"
            alert.runModal()
        }
    }

    /// 确认首次设置，空白名单也是有效选择。
    func finishSetup() {
        hasConfigured = true
        defaults.set(true, forKey: setupKey)
    }

    /// 保存调速偏好。游戏中打开时从此刻备份原速并应用第 8 档，关闭时立即恢复备份。
    func setAdjustsTrackpadSpeed(_ enabled: Bool) {
        guard !isRunning, enabled != adjustsTrackpadSpeed else { return }
        adjustsTrackpadSpeed = enabled
        defaults.set(enabled, forKey: adjustTrackpadKey)
        trackpadSettingsError = nil
        if isGameModeEnabled {
            let step = GameTrackpad.setGameMode(enabled)
            if !step.succeeded && step.skipped != true { trackpadSettingsError = step.message }
        }
    }

    /// 保存输入法自动切换偏好。游戏中打开时立即切到 ABC，关闭时立即切回豆包。
    func setAutoSwitchesInput(_ enabled: Bool) {
        guard !isRunning, enabled != autoSwitchesInput else { return }
        autoSwitchesInput = enabled
        defaults.set(enabled, forKey: autoSwitchInputKey)
        inputSettingsError = nil
        if isGameModeEnabled {
            let step = SystemControls.selectInput(enabled ? .abc : .doubao)
            if !step.succeeded && step.skipped != true { inputSettingsError = step.message }
        }
    }

    /// 保存进入游戏模式时是否自动打开所选应用的偏好。
    func setAutoLaunchEnabled(_ enabled: Bool) {
        guard !isRunning, enabled != autoLaunchEnabled else { return }
        autoLaunchEnabled = enabled
        defaults.set(enabled, forKey: autoLaunchEnabledKey)
    }

    /// 保存进入游戏模式时是否自动显示准星的偏好，是否立即显示由设置页结合当前会话处理。
    func setAutoEnablesCrosshair(_ enabled: Bool) {
        guard !isRunning, enabled != autoEnablesCrosshair else { return }
        autoEnablesCrosshair = enabled
        defaults.set(enabled, forKey: autoEnableCrosshairKey)
    }

    /// 保存进入游戏模式时是否自动关闭所有已打开窗口的偏好，下一次开启游戏模式时按该选择执行。
    /// - Parameter enabled: 是否在开启游戏模式后按下窗口左上角关闭按钮关闭所有窗口。
    func setAutoClosesWindows(_ enabled: Bool) {
        guard !isRunning, enabled != autoClosesWindows else { return }
        autoClosesWindows = enabled
        defaults.set(enabled, forKey: autoCloseWindowsKey)
    }

    /// 切换游戏模式充电至 100% 开关；游戏中修改时立即调整或恢复当前系统充电上限。
    /// - Parameter enabled: 是否在游戏模式期间临时把充电上限提高到 100%。
    func setChargesToFullInGameMode(_ enabled: Bool) {
        guard !isRunning, enabled != chargesToFullInGameMode else { return }
        chargesToFullInGameMode = enabled
        defaults.set(enabled, forKey: chargeToFullKey)
        guard isGameModeEnabled else { return }
        let step = enabled ? GameBattery.enterGameMode() : GameBattery.exitGameMode()
        recordBatteryResult(step)
    }

    /// 保存游戏模式是否自动调整音频的偏好，下一次进入或退出游戏模式时按该选择执行。
    /// - Parameter enabled: 是否在进入游戏模式时切换音频输出并调整音量、退出时静音。
    func setAutoAdjustsAudio(_ enabled: Bool) {
        guard !isRunning, enabled != autoAdjustsAudio else { return }
        autoAdjustsAudio = enabled
        defaults.set(enabled, forKey: autoAdjustAudioKey)
    }

    /// 从磁盘选择一个进入游戏模式时自动打开的应用，保存后自动启用该功能。
    func chooseAutoLaunchApp() {
        guard !isRunning else { return }
        let panel = NSOpenPanel()
        panel.title = "选择自动打开的应用"
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url, !isRunning else { return }

        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "无法选择该应用"
            alert.informativeText = "无法读取应用标识：\(url.deletingPathExtension().lastPathComponent)"
            alert.runModal()
            return
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let entry = AppEntry(id: id, name: name, icon: workspace.icon(forFile: url.path), path: url.path)
        autoLaunchApp = entry
        if let data = try? JSONEncoder().encode(SavedApp(id: entry.id, name: entry.name, path: entry.path)) {
            defaults.set(data, forKey: autoLaunchAppKey)
        }
        if !autoLaunchEnabled {
            autoLaunchEnabled = true
            defaults.set(true, forKey: autoLaunchEnabledKey)
        }
    }

    /// 串行切换系统设置并保存结果。开启前先标记会话，退出步骤结束后才清除标记。
    func setGameModeEnabled(_ enabled: Bool) async {
        guard hasConfigured, !isRunning, enabled != isGameModeEnabled else { return }
        isRunning = true
        trackpadSettingsError = nil
        defer {
            isRunning = false
            refreshRunningApps()
        }

        let completed: RunResult
        if enabled {
            isGameModeEnabled = true
            defaults.set(true, forKey: gameModeKey)
            defaults.set(LocalDayKey.make(), forKey: gameModeStartDayKey)
            completed = await enterGameMode()
        } else {
            // 恢复依据实际备份，即使游戏中关闭调速时恢复失败，退出也会重试。
            let trackpad = GameTrackpad.setGameMode(false)
            let battery = GameBattery.exitGameMode()
            recordBatteryResult(battery)
            let input = autoSwitchesInput
                ? SystemControls.selectInput(.doubao)
                : .skipped("自动切换输入法已关闭。")
            let volume = autoAdjustsAudio
                ? await SystemControls.setOutputVolume(muted: true)
                : .skipped("自动调整音频已关闭。")
            completed = RunResult(finishedAt: Date(), closed: [], remaining: [], input: input, volume: volume,
                                  finder: nil, windows: nil, externalAudio: nil, externalDisplay: nil, autoLaunch: nil,
                                  didExitGameMode: true, trackpad: trackpad, battery: battery)
            isGameModeEnabled = false
            defaults.set(false, forKey: gameModeKey)
            defaults.removeObject(forKey: gameModeStartDayKey)
        }
        result = completed
        if let data = try? JSONEncoder().encode(completed) { defaults.set(data, forKey: resultKey) }
        scheduleBatteryRestoreTimer()
    }

    /// 保存原触控板速度，准备输入法、声音及外屏，完成应用清理后再打开所选应用。
    private func enterGameMode() async -> RunResult {
        let trackpad = adjustsTrackpadSpeed ? GameTrackpad.setGameMode(true) : .skipped("触控板自动调速已关闭。")
        let battery = chargesToFullInGameMode
            ? GameBattery.enterGameMode()
            : .skipped("游戏模式充电至 100% 已关闭。")
        recordBatteryResult(battery)
        let allowed = Set(whitelist.map(\.id))
        let targets = eligibleApplications().compactMap { app -> (id: String, name: String, app: NSRunningApplication)? in
            guard let id = app.bundleIdentifier, !allowed.contains(id) else { return nil }
            return (id, app.localizedName ?? id, app)
        }
        for target in targets where !target.app.isTerminated {
            // 退出请求发出后，应用可以继续提示保存或取消退出。
            _ = target.app.terminate()
        }
        let quitIDs = Set(targets.map(\.id))

        let input = autoSwitchesInput
            ? SystemControls.selectInput(.abc)
            : .skipped("自动切换输入法已关闭。")
        let windowTask: Task<StepResult, Never>?
        if autoClosesWindows {
            let windowApplications = windowClosingApplications().compactMap { app -> (pid: pid_t, name: String)? in
                guard let id = app.bundleIdentifier, !quitIDs.contains(id) else { return nil }
                return (app.processIdentifier, app.localizedName ?? id)
            }
            // 退出目标会随进程结束自然关闭窗口，这里只按关闭按钮关闭保留运行应用的窗口。
            windowTask = Task { @MainActor in
                await SystemControls.closeOpenWindows(in: windowApplications)
            }
        } else {
            windowTask = nil
        }

        // 清理应用和外屏准备可同时进行，退出确认仍按原来的等待上限处理。
        let deadline = ContinuousClock.now + .seconds(4)
        let external = await prepareExternalDisplay(adjustsAudio: autoAdjustsAudio)
        let volume: StepResult
        if !autoAdjustsAudio {
            volume = .skipped("自动调整音频已关闭。")
        } else if external.audio?.succeeded == true, GameAudioOutput.currentDeviceHasAdjustableVolume() == false {
            volume = .skipped("显示器音量由设备控制，跳过系统音量 50% 设置。")
        } else {
            volume = await SystemControls.setOutputVolume(muted: false)
        }

        while ContinuousClock.now < deadline && targets.contains(where: { !$0.app.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let remainingIDs = Set(targets.filter { !$0.app.isTerminated }.map(\.id))
        var recordedIDs = Set<String>()
        var closed = [String]()
        var remaining = [String]()
        for target in targets where recordedIDs.insert(target.id).inserted {
            if remainingIDs.contains(target.id) {
                remaining.append(target.name)
            } else {
                closed.append(target.name)
            }
        }
        let windowResult: StepResult
        if let windowTask {
            windowResult = await windowTask.value
        } else {
            windowResult = .skipped("自动关闭所有窗口已关闭。")
        }
        let autoLaunch = await openAutoLaunchApp()
        return RunResult(
            finishedAt: Date(),
            closed: closed.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            remaining: remaining.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            input: input,
            volume: volume,
            finder: nil,
            windows: windowResult,
            externalAudio: external.audio,
            externalDisplay: external.display,
            autoLaunch: autoLaunch,
            didExitGameMode: false,
            trackpad: trackpad,
            battery: battery
        )
    }

    /// 仅选可清理的普通应用，设置预览和执行过程都避开当前自动打开的应用、Finder 及系统桌面组件。
    private func eligibleApplications() -> [NSRunningApplication] {
        let protectedID = autoLaunchEnabled ? autoLaunchApp?.id : nil
        return workspace.runningApplications.filter { app in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != NSRunningApplication.current.processIdentifier,
                  let id = app.bundleIdentifier, !id.isEmpty,
                  id != "com.apple.finder",
                  protectedID != id,
                  let url = app.bundleURL else { return false }
            return !url.path.hasPrefix("/System/Library/")
        }
    }

    /// 枚举需要关闭窗口的应用进程，覆盖普通应用、访达以及带窗口的菜单栏应用。
    /// - Returns: 排除当前工具自身和系统界面组件后的运行应用列表。
    private func windowClosingApplications() -> [NSRunningApplication] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return workspace.runningApplications.filter { app in
            guard !app.isTerminated,
                  app.processIdentifier != selfPID,
                  let id = app.bundleIdentifier, !id.isEmpty,
                  let url = app.bundleURL else { return false }
            if id == "com.apple.finder" { return true }
            guard !url.path.hasPrefix("/System/Library/") else { return false }
            return app.activationPolicy != .prohibited
        }
    }

    /// 选定外接显示器后先按开关决定是否切换媒体输出，再设置显示档位。显示模式发生变化时重新确认 HDMI 路由。
    /// - Parameter adjustsAudio: 是否允许自动把默认媒体输出切到外接显示器对应的音频设备。
    private func prepareExternalDisplay(adjustsAudio: Bool) async -> (audio: StepResult?, display: StepResult) {
        switch GameDisplay.selectExternal() {
        case .unavailable(let step):
            return (nil, step)
        case .selected(let display):
            var audio: StepResult
            if !adjustsAudio {
                audio = .skipped("自动调整音频已关闭。")
            } else if let name = display.name {
                audio = await GameAudioOutput.selectExternalDisplay(named: name)
            } else {
                audio = .skipped("无法用显示器名称唯一匹配声音输出，跳过声音切换。")
            }

            let resolution = await Task.detached(priority: .userInitiated) { display.setGameResolution() }.value
            if resolution.didReconfigure, adjustsAudio, let name = display.name {
                // HDMI 重新协商可能暂时移除音频设备，稍后重新匹配并确认当前路由。
                try? await Task.sleep(for: .milliseconds(300))
                audio = await GameAudioOutput.selectExternalDisplay(named: name)
            }
            return (audio, resolution.step)
        }
    }

    /// 通过系统工作区打开设置中选择的应用。已运行时使用现有应用包并唤回当前实例。
    private func openAutoLaunchApp() async -> StepResult {
        guard autoLaunchEnabled else { return .skipped("自动打开应用已关闭。") }
        guard let target = autoLaunchApp else { return .skipped("未选择自动打开的应用。") }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: target.id)
        guard let url = running.first(where: { !$0.isTerminated })?.bundleURL
                ?? workspace.urlForApplication(withBundleIdentifier: target.id)
                ?? target.path.map({ URL(fileURLWithPath: $0) }) else {
            return StepResult(succeeded: false, message: "未找到已安装的 \(target.name)。")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        do {
            _ = try await workspace.openApplication(at: url, configuration: configuration)
            return StepResult(succeeded: true, message: "\(target.name) 已打开。")
        } catch {
            return StepResult(succeeded: false, message: "无法打开 \(target.name)（\(error.localizedDescription)）。")
        }
    }

    /// 优先读取当前安装位置，再用原路径找可移动磁盘等位置上的应用图标。
    private func makeEntry(_ saved: SavedApp) -> AppEntry {
        let installed = workspace.urlForApplication(withBundleIdentifier: saved.id)?.path
        let path = installed ?? saved.path
        let icon = path.map { workspace.icon(forFile: $0) } ?? workspace.icon(for: .applicationBundle)
        return AppEntry(id: saved.id, name: saved.name, icon: icon, path: path)
    }

    /// 按本地显示名称排序，名称相同时使用应用标识排序。
    private static func sorted(_ apps: [AppEntry]) -> [AppEntry] {
        apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// 写入白名单的应用标识和显示信息，图标由系统提供。
    private func saveWhitelist() {
        whitelist = Self.sorted(whitelist)
        let saved = whitelist.map { SavedApp(id: $0.id, name: $0.name, path: $0.path) }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: whitelistKey) }
    }
}
