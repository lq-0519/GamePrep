import AppKit
import Carbon
import Combine // 订阅会话状态，让角标和设置页同步更新。
import SwiftUI

/// 管理菜单栏交互和设置窗口，整个进程仅保留一个设置窗口实例。
@MainActor
final class GamePrepDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    /// 持有设置和执行状态，供菜单栏与设置窗口共同使用。
    private let model = GamePrepModel()
    /// 持有登录项管理对象，在启动和打开设置时同步系统状态。
    private let loginItem = LoginItemSettings()
    /// 显示器变化时统一刷新逻辑屏幕，供角标和准星定位。
    private let displays = GameOverlayDisplays()
    /// 持有独立游戏监控和持久化的浮层设置。
    private lazy var monitor = GameMonitor(displays: displays)
    /// 菜单栏和设置页操作同一个准星，切换前台应用时继续显示。
    private lazy var crosshair = GameCrosshair(displays: displays)
    /// 保持系统状态栏按钮存活，直到用户退出工具。
    private var statusItem: NSStatusItem?
    /// 持有游戏会话的订阅，在启动和模式变更时按模型的实际状态刷新角标。
    private var modeObservation: AnyCancellable? // 订阅的生命周期与菜单栏按钮一致。
    /// 复用设置窗口及其滚动位置，关闭窗口时保留窗口实例。
    private var settingsWindow: NSWindow?
    /// 最后一次右键所要求的状态，连续点击时按最新选择决定是否还需切换。
    private var wantsGameMode = false
    /// 同一时间仅执行一组系统操作，确保退出静音发生在开启音量设置完成之后。
    private var modeTask: Task<Void, Never>?
    /// 开启游戏模式前显示在菜单栏图标下方的二次确认弹窗。
    private var confirmationPopover: NSPopover?

    /// 安装菜单栏按钮和默认登录项，手动首次打开时显示设置。
    func applicationDidFinishLaunching(_ notification: Notification) {
        let shouldShowSetup = !model.hasConfigured && !launchedAtLogin
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) // 按带角标的图像宽度为按钮分配空间。
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("游戏模式")
        }
        // 跨天残留的游戏模式会在启动后自动关闭，先按将关闭的状态收起准星和监控。
        let willAutoDisable = model.shouldAutoDisableGameModeForNewDay
        wantsGameMode = model.isGameModeEnabled && !willAutoDisable
        if wantsGameMode && model.autoEnablesCrosshair { crosshair.setEnabled(true) }
        updateStatus(isEnabled: model.isGameModeEnabled)
        modeObservation = model.$isGameModeEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled {
                    // 自动关闭跨天游戏模式时同步收起准星和监控浮层，保持界面与模型状态一致。
                    self.wantsGameMode = false
                    self.closeGameModeConfirmation()
                    self.crosshair.setEnabled(false)
                    self.monitor.isEnabled = false
                }
                self.updateStatus(isEnabled: enabled)
            }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(runningApplicationsChanged(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(runningApplicationsChanged(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(foregroundApplicationChanged(_:)),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        loginItem.applyDefaultIfNeeded()
        if shouldShowSetup { showSettings() }
        monitor.start()
        if willAutoDisable {
            Task { @MainActor in await model.autoDisableGameModeForNewDayIfNeeded() }
        }
    }

    /// 回到应用时更新登录时启动的状态，接受用户在系统设置中的操作。
    func applicationDidBecomeActive(_ notification: Notification) {
        loginItem.refreshStatus()
    }

    /// 热插拔和镜像变化后重新计算浮层所在的逻辑屏幕。
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        displays.refresh()
        monitor.refreshDisplays()
        crosshair.refreshPosition()
    }

    /// 退出工具前主动关闭浮层并回收正在运行的采集器。
    func applicationWillTerminate(_ notification: Notification) {
        closeGameModeConfirmation()
        crosshair.setEnabled(false)
        monitor.shutdown()
    }

    /// 从「应用程序」再次打开游戏模式时，唤回同一个设置窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// 根据菜单栏按钮 `sender` 的点击类型打开设置或切换游戏模式。打开设置时以指针所在屏幕为准。
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard NSApp.currentEvent?.type == .rightMouseUp, model.hasConfigured else {
            closeGameModeConfirmation()
            // 菜单栏图标可出现在多块屏幕上，用全局指针位置区分点击来自哪块屏幕。
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
                ?? sender.window?.screen
            showSettings(on: screen)
            return
        }
        // 从关闭状态开启时需要先二次确认；已经开启或正在切换时直接处理。
        if !wantsGameMode && !model.isGameModeEnabled {
            guard !model.isRunning, modeTask == nil, confirmationPopover == nil else { return }
            showGameModeConfirmation(from: sender)
            return
        }
        wantsGameMode.toggle()
        applyOverlayStateForModeChange()
        startModeTransitionIfNeeded()
        updateStatus(isEnabled: model.isGameModeEnabled) // 立即显示沙漏，并保留当前会话状态的角标。
    }

    /// 在菜单栏图标正下方展示开启游戏模式的二次确认弹窗。
    /// - Parameter button: 被点击的菜单栏按钮，用作弹窗的锚点。
    private func showGameModeConfirmation(from button: NSStatusBarButton) {
        let preview = model.makeGameModeConfirmationPreview()
        let content = GameModeConfirmationView(
            preview: preview,
            onCancel: { [weak self] in
                self?.closeGameModeConfirmation()
            },
            onConfirm: { [weak self] in
                self?.confirmGameModeEnable()
            }
        )
        let controller = NSHostingController(rootView: content)
        let fittingSize = controller.sizeThatFits(in: NSSize(width: 280, height: 460))
        let contentSize = NSSize(width: 280, height: max(min(fittingSize.height, 460), 120))
        controller.preferredContentSize = contentSize

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = contentSize
        confirmationPopover = popover
        // 菜单栏临时弹窗需要应用处于激活状态，按钮才能正常接收点击和键盘操作。
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// 用户确认后关闭二次确认弹窗，并开始执行开启游戏模式的流程。
    private func confirmGameModeEnable() {
        closeGameModeConfirmation()
        wantsGameMode = true
        applyOverlayStateForModeChange()
        startModeTransitionIfNeeded()
        updateStatus(isEnabled: model.isGameModeEnabled)
    }

    /// 关闭二次确认弹窗并释放引用，避免残留弹窗影响下一次右键。
    private func closeGameModeConfirmation() {
        confirmationPopover?.close()
        confirmationPopover = nil
    }

    /// 弹窗因点击外部或按 Esc 自动收起时清理引用，保证下一次右键还能正常弹出确认。
    /// - Parameter notification: 系统发出的弹窗关闭通知。
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover,
              popover === confirmationPopover else { return }
        confirmationPopover = nil
    }

    /// 根据最新的目标状态同步准星和监控浮层，开启时遵循自动显示准星的设置。
    private func applyOverlayStateForModeChange() {
        // 关闭游戏模式时始终收起准星；开启时仅在自动显示开关打开时自动显示。
        if !wantsGameMode || model.autoEnablesCrosshair {
            crosshair.setEnabled(wantsGameMode)
        }
        monitor.isEnabled = wantsGameMode
    }

    /// 在需要时启动串行切换任务，直到模型状态与最新点击目标一致。
    private func startModeTransitionIfNeeded() {
        guard modeTask == nil else { return }
        modeTask = Task { @MainActor in
            while wantsGameMode != model.isGameModeEnabled {
                await model.setGameModeEnabled(wantsGameMode)
            }
            modeTask = nil
            updateStatus(isEnabled: model.isGameModeEnabled) // 切换完成后恢复手柄，显示最终状态。
        }
    }

    /// 更新设置页的进程列表，并让浮层丢弃已退出进程的帧率数据。
    @objc private nonisolated func runningApplicationsChanged(_ notification: Notification) {
        let terminatedPID = notification.name == NSWorkspace.didTerminateApplicationNotification
            ? (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            : nil
        Task { @MainActor in
            if let terminatedPID { monitor.applicationTerminated(pid: terminatedPID) }
            guard settingsWindow?.isVisible == true else { return }
            model.refreshRunningApps()
        }
    }

    /// 切换前台应用时分别更新准星位置和监控数据源，两个浮层各自响应自己的开关。
    @objc private nonisolated func foregroundApplicationChanged(_ notification: Notification) {
        Task { @MainActor in
            crosshair.refreshPosition()
            monitor.foregroundChanged()
        }
    }

    /// 打开或唤回设置窗口。`screen` 是点击菜单栏图标的屏幕，未指定时沿用窗口原有位置。
    private func showSettings(on screen: NSScreen? = nil) {
        model.refreshRunningApps()
        loginItem.refreshStatus()
        let window: NSWindow
        if let existing = settingsWindow {
            window = existing
        } else {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "游戏模式"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 510, height: 420)
            window.contentViewController = NSHostingController(rootView: SettingsView(
                model: model, loginItem: loginItem, monitor: monitor, crosshair: crosshair
            ))
            window.setFrameAutosaveName("GamePrepSettings")
            if !window.setFrameUsingName("GamePrepSettings") { window.center() }
            settingsWindow = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let screen, !screen.frame.contains(window.frame) {
            // 跨屏时保留窗口大小并居中。放不下时贴齐可用区域的左上边缘，保留标题栏的操作入口。
            let visible = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(
                x: max(visible.minX, visible.midX - window.frame.width / 2),
                y: min(visible.maxY, visible.midY + window.frame.height / 2)
            ))
        }
        // 菜单栏点击可能仍让其他应用保持活跃，打开设置时显式激活本应用，让窗口接收键盘输入。
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    /// 读取 macOS 启动事件中的登录项标记，以便自动启动时留在菜单栏。
    private var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// 让角标和辅助功能描述反映当前会话状态，提示文字同时说明下一次右键的动作。
    private func updateStatus(isEnabled: Bool) { // 切换期间传入模型已生效的状态。
        guard let button = statusItem?.button else { return }
        let action = wantsGameMode ? "关闭" : "开启"
        let state = (isEnabled ? "已开启" : "已关闭") + (modeTask != nil ? "（切换中）" : "") // 朗读和悬停提示包含角标状态及切换进度。
        let description = "游戏模式\(state) · 左键设置 · 右键\(action)"
        button.image = GameModeStatusIcon.image(isEnabled: isEnabled, isSwitching: modeTask != nil) // 使用相同的会话状态绘制角标。
        button.setAccessibilityLabel(description)
        button.toolTip = description
    }
}

/// 在主线程启动菜单栏应用，设置窗口关闭后继续回应菜单栏点击。
@main
@MainActor
enum GamePrepApp {
    /// 在整个 AppKit 事件循环中保持应用代理存活。
    static func main() {
        let app = NSApplication.shared
        let delegate = GamePrepDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
