import AppKit
import Carbon
import SwiftUI

/// 管理菜单栏交互和设置窗口，整个进程仅保留一个设置窗口实例。
@MainActor
final class GamePrepDelegate: NSObject, NSApplicationDelegate {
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
    /// 复用设置窗口及其滚动位置，关闭窗口时保留窗口实例。
    private var settingsWindow: NSWindow?
    /// 最后一次右键所要求的状态，连续点击时按最新选择决定是否还需切换。
    private var wantsGameMode = false
    /// 同一时间仅执行一组系统操作，确保退出静音发生在开启音量设置完成之后。
    private var modeTask: Task<Void, Never>?

    /// 安装菜单栏按钮和默认登录项，手动首次打开时显示设置。
    func applicationDidFinishLaunching(_ notification: Notification) {
        let shouldShowSetup = !model.hasConfigured && !launchedAtLogin
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("游戏模式")
        }
        wantsGameMode = model.isGameModeEnabled
        if wantsGameMode { crosshair.setEnabled(true) }
        updateStatus()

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
        crosshair.setEnabled(false)
        monitor.shutdown()
    }

    /// 从「应用程序」再次打开游戏模式时，唤回同一个设置窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// 左键打开设置。右键立即切换两个浮层，再按最新目标串行执行开启或退出动作。
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard NSApp.currentEvent?.type == .rightMouseUp else {
            showSettings()
            return
        }
        guard model.hasConfigured else {
            showSettings()
            return
        }
        wantsGameMode.toggle()
        crosshair.setEnabled(wantsGameMode)
        monitor.isEnabled = wantsGameMode
        if modeTask == nil {
            modeTask = Task { @MainActor in
                while wantsGameMode != model.isGameModeEnabled {
                    await model.setGameModeEnabled(wantsGameMode)
                }
                modeTask = nil
                updateStatus()
            }
        }
        updateStatus()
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

    /// 打开或唤回白名单及执行结果窗口。
    private func showSettings() {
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

    /// 用实心手柄表示已开启，切换期间显示沙漏。提示文字随下一次右键的动作一起更新。
    private func updateStatus() {
        guard let button = statusItem?.button else { return }
        let action = wantsGameMode ? "关闭" : "开启"
        let state = modeTask != nil ? "切换中" : (wantsGameMode ? "已开启" : "已关闭")
        let symbol = modeTask != nil ? "hourglass" : (wantsGameMode ? "gamecontroller.fill" : "gamecontroller")
        let description = "游戏模式\(state) · 左键设置 · 右键\(action)"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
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
