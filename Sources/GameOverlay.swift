import AppKit
import ColorSync
import CoreGraphics

/// 创建透明、点击穿透的非激活面板，让角标和准星可以跟随游戏进入全屏空间。
@MainActor
func makeGameOverlayPanel(content: NSView) -> NSPanel {
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.animationBehavior = .none
    panel.contentView = content
    return panel
}

/// 设置页中的一个逻辑屏幕。同组镜像屏共用一个显示选项。
struct GameMonitorDisplay: Identifiable, Equatable {
    /// 优先用显示器 UUID，便于拔插后恢复原选择。
    let id: String
    /// macOS 提供的显示器名称，镜像组带有说明。
    let name: String
}

/// 为准星和监控角标共用一份显示器拓扑，两个浮层分别保留各自上次所在的屏幕。
@MainActor
final class GameOverlayDisplays {
    /// 同时保存屏幕的 AppKit 对象和 Quartz 坐标，用于判断前台窗口位于哪块屏幕。
    private struct ScreenTarget {
        /// 设置页选择的逻辑屏幕信息。
        let display: GameMonitorDisplay
        /// 逻辑屏幕的 Core Graphics 标识，用于识别主屏与镜像组。
        let displayID: CGDirectDisplayID
        /// AppKit 用于创建和定位浮层的屏幕对象。
        let screen: NSScreen
        /// 此屏幕在 Quartz 全局坐标中的范围，原点在左上方。
        let quartzBounds: CGRect
    }

    /// 前台应用的主要可见窗口，保留所在位置与实际的窗口服务器层级。
    private struct ForegroundWindow {
        /// Quartz 屏幕坐标，用于判断窗口是否覆盖浮层所在显示器。
        let bounds: CGRect
        /// 窗口服务器的层级，某些游戏进入全屏后会高于普通浮窗。
        let layer: Int
    }

    /// 浮层所在的显示器，以及同屏全屏窗口可能需要避开的层级。
    struct Placement {
        /// 记录实际选中的逻辑屏幕，在切回设置或暂时读不到窗口时维持位置。
        let displayID: String
        /// AppKit 用来定位准星或角标的目标显示器。
        let screen: NSScreen
        /// 满屏窗口的层级。普通窗口、桌面或副屏上的浮层不设置此值。
        let coveringWindowLayer: Int?
    }

    /// 按系统顺序保存逻辑屏幕，镜像组只保留一个可放置窗口的目标。
    private var screens: [ScreenTarget] = []

    /// 供监控设置展示名称和持久标识，屏幕坐标仅用于内部定位。
    var availableDisplays: [GameMonitorDisplay] { screens.map(\.display) }

    /// 首次创建时读取已连接的屏幕，后续由显示配置变化通知触发刷新。
    init() { refresh() }

    /// 屏幕插拔、切换镜像或改变分辨率后，重新读取逻辑屏幕和坐标范围。
    func refresh() {
        var groups: [CGDirectDisplayID: ScreenTarget] = [:]
        var displayOrder: [CGDirectDisplayID] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = number.uint32Value
            let source = CGDisplayMirrorsDisplay(displayID)
            let groupID = source == kCGNullDirectDisplay ? CGDisplayPrimaryDisplay(displayID) : source
            if groups[groupID] == nil { displayOrder.append(groupID) }
            guard groups[groupID] == nil || displayID == groupID else { continue }
            let uuid = CGDisplayCreateUUIDFromDisplayID(groupID)?.takeRetainedValue()
            let id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? String(groupID)
            let name = screen.localizedName + (CGDisplayIsInMirrorSet(displayID) != 0 ? "（镜像）" : "")
            groups[groupID] = ScreenTarget(
                display: GameMonitorDisplay(id: id, name: name),
                displayID: groupID,
                screen: screen,
                quartzBounds: CGDisplayBounds(displayID)
            )
        }
        screens = displayOrder.compactMap { groups[$0] }
    }

    /// 排除桌面、本工具和常见启动界面，等待用户实际打开想观察的前台应用。
    static var foregroundApplication: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName?.lowercased() ?? ""
        let windowsApp = app.bundleIdentifier?.hasPrefix("com.codeweavers.CrossOverHelper.") == true
            || name.hasSuffix(".exe")
        guard app.activationPolicy == .regular || windowsApp,
              !app.isTerminated, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        switch app.bundleIdentifier {
        case "com.apple.finder", "com.apple.loginwindow", "com.codeweavers.CrossOver", "com.valvesoftware.steam":
            return nil
        default:
            guard !name.contains("launcher"), name != "steam", name != "steam.exe" else { return nil }
            return app
        }
    }

    /// 优先使用指定的在线显示器，否则跟随前台窗口；缺少窗口时复用调用方上次的屏幕。
    func placement(
        for application: NSRunningApplication?, preferredDisplayID: String? = nil, fallbackDisplayID: String?
    ) -> Placement? {
        let window = application.flatMap { foregroundWindow(pid: $0.processIdentifier) }
        let fixed = preferredDisplayID.flatMap { id in screens.first { $0.display.id == id } }
        let selected = fixed ?? preferredScreen(for: window, fallbackDisplayID: fallbackDisplayID)
        return selected.map { selected in
            let coveringLayer = window.flatMap { window in
                let screenArea = area(selected.quartzBounds)
                let covered = area(window.bounds.intersection(selected.quartzBounds))
                // 给游戏全屏窗口的边缘保留少量坐标误差，普通窗口则保持原有层级。
                return screenArea > 0 && covered >= screenArea * 0.98 ? window.layer : nil
            }
            return Placement(displayID: selected.display.id, screen: selected.screen, coveringWindowLayer: coveringLayer)
        }
    }

    /// 自动定位时选窗口与屏幕交叠最多的一块。没有窗口时复用上次选择，首次参考指针或主屏。
    private func preferredScreen(for window: ForegroundWindow?, fallbackDisplayID: String?) -> ScreenTarget? {
        if let window, let selected = screens.max(by: {
            area(window.bounds.intersection($0.quartzBounds)) < area(window.bounds.intersection($1.quartzBounds))
        }), area(window.bounds.intersection(selected.quartzBounds)) > 0 {
            return selected
        }
        let mouseLocation = NSEvent.mouseLocation
        return screens.first { $0.display.id == fallbackDisplayID }
            ?? screens.first { $0.screen.frame.contains(mouseLocation) }
            ?? screens.first { $0.displayID == CGMainDisplayID() }
            ?? screens.first
    }

    /// 读取指定进程面积最大的可见窗口，避免图层较低的辅助窗口掩盖真正的全屏窗口。
    private func foregroundWindow(pid: pid_t) -> ForegroundWindow? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var biggest: ForegroundWindow?
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width >= 120, rect.height >= 80
            else { continue }
            if area(rect) > area(biggest?.bounds ?? .null) {
                biggest = ForegroundWindow(bounds: rect, layer: layer)
            }
        }
        return biggest
    }

    /// 给窗口和屏幕交集排序，空交集按零面积处理。
    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
