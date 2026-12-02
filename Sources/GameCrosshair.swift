import AppKit
import Combine
import CoreGraphics

/// 控制独立于帧率监控的屏幕准星。显示状态仅在本次运行中有效，颜色保存在本机。
@MainActor
final class GameCrosshair: ObservableObject {
    /// 设置页和菜单栏共用的开关，启动时保持关闭。
    @Published private(set) var isEnabled = false
    /// 将预设和系统选色器的输入统一为不透明的 sRGB 颜色，供设置页和绘图共用。
    @Published private(set) var color: NSColor
    /// 以红、绿、蓝三个分量保存所选颜色，新安装时使用白色。
    private let colorKey = "gamePrepCrosshairSRGB"
    /// 使用游戏监控相同的逻辑屏幕列表和窗口定位规则。
    private let displays: GameOverlayDisplays
    /// 切回设置或暂时读不到窗口位置时，停留在上一次显示准星的屏幕。
    private var lastDisplayID: String?
    /// 只在首次显示时创建窗口，切换屏幕及手动开关都复用这一个面板。
    private lazy var panel = makeGameOverlayPanel(content: mark)
    /// 负责绘制准星，重新定位时无需重建视图。
    private let mark = CrosshairView()
    /// 仅在准星开启时运行，用于发现同一游戏移动到其他屏幕或切换全屏。
    private var trackingTask: Task<Void, Never>?

    /// 读取上次选择的颜色；偏好缺失或包含无效分量时恢复为白色。
    init(displays: GameOverlayDisplays) {
        self.displays = displays
        if let rgb = UserDefaults.standard.array(forKey: colorKey) as? [Double],
           rgb.count == 3, rgb.allSatisfy({ (0...1).contains($0) }) {
            color = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        } else {
            color = .white
        }
    }

    /// 开启时先在点击所在屏幕显示，随后跟随前台游戏。关闭时立即撤下窗口并停止定位。
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            mark.color = color
            refreshPosition(followForeground: false)
            trackingTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.refreshPosition()
                }
            }
        } else {
            trackingTask?.cancel()
            trackingTask = nil
            lastDisplayID = nil
            panel.orderOut(nil)
        }
    }

    /// 保存可以在下次启动时还原的 sRGB 分量，已显示的准星立即使用新颜色。
    func setColor(_ selection: NSColor) {
        guard let rgb = selection.usingColorSpace(.sRGB) else { return }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Double(min(1, max(0, $0))) }
        let opaque = NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1)
        guard opaque != color else { return }
        color = opaque
        UserDefaults.standard.set(components, forKey: colorKey)
        mark.color = opaque
    }

    /// 根据游戏位置和显示模式调整准星，以完整屏幕的中心布局，避开菜单栏和程序坞引入的偏移。
    func refreshPosition(followForeground: Bool = true) {
        guard isEnabled else { return }
        let target = followForeground ? GameOverlayDisplays.foregroundApplication : nil
        guard let placement = displays.placement(for: target, fallbackDisplayID: lastDisplayID) else {
            panel.orderOut(nil)
            return
        }
        lastDisplayID = placement.displayID
        let screen = placement.screen.frame
        let size = CrosshairView.side
        let frame = NSRect(x: screen.midX - size / 2, y: screen.midY - size / 2, width: size, height: size)
        // 常规游戏使用高层面板；遇到更高的同屏全屏窗口时，再提升到其上方一级。
        var level = NSWindow.Level.screenSaver
        if let layer = placement.coveringWindowLayer, layer >= level.rawValue {
            let maximum = Int(CGWindowLevelForKey(.maximumWindow))
            level = NSWindow.Level(rawValue: min(layer, maximum - 1) + 1)
        }
        if panel.level != level { panel.level = level }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

/// 在透明的小窗口中央绘制十字和细描边，保持浅色、深色游戏场景中的辨识度。
private final class CrosshairView: NSView {
    /// 面板只覆盖十字周围的 20 点区域，所有鼠标事件由后方窗口接收。
    static let side: CGFloat = 20
    /// 只有颜色发生变化时才请求重绘；移动准星由窗口系统直接处理。
    var color: NSColor = .white {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    /// 用同一路径先绘制暗色轮廓，再绘制所选颜色，使横线和竖线在屏幕中心相交。
    override func draw(_ dirtyRect: NSRect) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: center.x - 8, y: center.y))
        path.line(to: CGPoint(x: center.x + 8, y: center.y))
        path.move(to: CGPoint(x: center.x, y: center.y - 8))
        path.line(to: CGPoint(x: center.x, y: center.y + 8))
        path.lineCapStyle = .round
        NSColor.black.withAlphaComponent(0.75).setStroke()
        path.lineWidth = 4
        path.stroke()
        color.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}
