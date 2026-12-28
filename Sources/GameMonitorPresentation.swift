import AppKit
import CoreGraphics
import SwiftUI

/// 在游戏显示器上复用一个轻量浮层，显示时保持游戏的键盘和鼠标焦点。
@MainActor
final class GameMonitorHUD {
    /// 下方角标使用仅高于程序坞一级的层级，程序坞弹出时角标仍可见。
    private static let lowerCornerLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)

    /// 由 AppKit 绘制背景和文字，避免指标更新时重建窗口或 SwiftUI 视图。
    private let content = GameMonitorHUDContent()

    /// 仅在有可显示的内容时创建面板，之后在显示器之间移动同一个窗口。
    private var panel: NSPanel?

    /// 创建能加入游戏全屏空间的非激活面板，并让所有鼠标事件透传给后面的窗口。
    private func makePanel() -> NSPanel {
        content.setAccessibilityElement(true)
        return makeGameOverlayPanel(content: content)
    }

    /// 以整块屏幕的边缘摆放角标，上方避开菜单栏和开孔，透明度同时应用于文字和底板。
    /// `layout` 决定各指标纵向排列还是横向平铺。
    /// `coveringWindowLayer` 表示同屏前台全屏窗口的层级，没有这类窗口时恢复普通层级。
    func show(
        lines: [String], layout: GameMonitorLayout, corner: GameMonitorCorner, fontSize: Double, transparency: Double,
        screen: NSScreen, coveringWindowLayer: Int?
    ) {
        let frame = screen.frame
        let atTop = corner == .topLeft || corner == .topRight
        let topInset = atTop ? max(screen.safeAreaInsets.top, frame.maxY - screen.visibleFrame.maxY) : 0
        let margin: CGFloat = 12
        let usableWidth = frame.width - 2 * margin
        guard !lines.isEmpty, usableWidth >= 64 else {
            hide()
            return
        }

        content.update(lines: lines, fontSize: fontSize, layout: layout)
        let size = content.preferredSize
        guard frame.height - topInset >= size.height + 2 * margin else {
            hide()
            return
        }

        let width = min(size.width, usableWidth)
        let onRight = corner == .topRight || corner == .bottomRight
        let position = NSRect(
            x: onRight ? frame.maxX - margin - width : frame.minX + margin,
            y: atTop ? frame.maxY - topInset - margin - size.height : frame.minY + margin,
            width: width,
            height: size.height
        )
        let panel = self.panel ?? makePanel()
        self.panel = panel
        var level: NSWindow.Level = atTop ? .floating : Self.lowerCornerLevel
        // 独占全屏游戏可能高于系统菜单。角标跟随同屏游戏窗口升一级，并限制在系统允许的最高层。
        if let coveringWindowLayer, coveringWindowLayer >= level.rawValue {
            let maximum = Int(CGWindowLevelForKey(.maximumWindow))
            level = NSWindow.Level(rawValue: min(coveringWindowLayer, maximum - 1) + 1)
        }
        if panel.level != level { panel.level = level }
        // 整体透明度为零时保留半透明底板原本的外观，避免在每次采样时重复设置窗口。
        let opacity = CGFloat(1 - transparency)
        if panel.alphaValue != opacity { panel.alphaValue = opacity }
        if panel.frame != position {
            if panel.frame.size != position.size { content.needsDisplay = true }
            panel.setFrame(position, display: false)
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    /// 隐藏浮层但保留窗口，切换游戏窗口或恢复监测时可以继续复用。
    func hide() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
    }
}

/// 根据当前指标绘制一块半透明底板，只有显示文字或字号真的变化时才重新测量。
private final class GameMonitorHUDContent: NSView {
    /// 所有指标使用同一字体，固定宽度数字可以避免常见数值变化导致浮层抖动。
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)

    /// 保留上一批指标文字，用于去重和下一次重绘。
    private var lines: [String] = []

    /// 当前采用的排列方式，切换后重新测量尺寸并重绘所有指标。
    private var layout: GameMonitorLayout = .vertical

    /// 以当前字体求出的行高，留出字体回退和指标之间所需的间距。
    private var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 3 }

    /// 横向平铺时相邻两项之间的间距，随字号放大以保持清晰分隔。
    private var itemSpacing: CGFloat { ceil(font.pointSize) }

    /// 文字与浮层边沿之间的留白，测量和绘制使用同一尺寸。
    private let horizontalPadding: CGFloat = 10

    /// 为首尾文字留出余量，避免圆角处与文字相交。
    private let verticalPadding: CGFloat = 6

    /// 由当前文本决定的自然大小，面板可以根据屏幕可用宽度收窄。
    private(set) var preferredSize: NSSize = .zero

    /// 使第一条指标从浮层顶边开始，文字向下依次排列。
    override var isFlipped: Bool { true }

    /// 仅在指标、字号或排列方式变化时更新内容，避免重复测量和标记重绘。
    /// - Parameters:
    ///   - lines: 按指标顺序排列好的读数文本，每一项独立显示。
    ///   - fontSize: 所有读数共用的字号，以 AppKit 点为单位。
    ///   - layout: 读数的排列方式，纵向时每项一行，横向时所有项平铺在同一行。
    func update(lines: [String], fontSize: Double, layout: GameMonitorLayout) {
        let size = CGFloat(fontSize)
        guard self.lines != lines || font.pointSize != size || self.layout != layout else { return }
        self.lines = lines
        self.layout = layout
        if font.pointSize != size {
            font = .monospacedSystemFont(ofSize: size, weight: .medium)
        }
        let widths = lines.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
        switch layout {
        case .vertical:
            let longest = widths.max() ?? 0
            preferredSize = NSSize(
                width: longest + 2 * horizontalPadding,
                height: CGFloat(lines.count) * lineHeight + 2 * verticalPadding
            )
        case .horizontal:
            let spacing = CGFloat(max(0, lines.count - 1)) * itemSpacing
            preferredSize = NSSize(
                width: widths.reduce(0, +) + spacing + 2 * horizontalPadding,
                height: lineHeight + 2 * verticalPadding
            )
        }
        setAccessibilityLabel(lines.joined(separator: "，"))
        needsDisplay = true
    }

    /// 绘制半透明圆角底板，并按当前排列方式摆放每一项指标。
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        switch layout {
        case .vertical:
            drawVertically(attributes: attributes)
        case .horizontal:
            drawHorizontally(attributes: attributes)
        }
    }

    /// 在纵向排列下逐行绘制指标，每行占满可用宽度并在空间不足时截断尾部。
    /// - Parameters:
    ///   - attributes: 所有指标共用的字体和文字颜色。
    private func drawVertically(attributes: [NSAttributedString.Key: Any]) {
        let width = max(0, bounds.width - 2 * horizontalPadding)
        for (index, line) in lines.enumerated() {
            let row = NSRect(
                x: horizontalPadding,
                y: verticalPadding + CGFloat(index) * lineHeight,
                width: width,
                height: lineHeight
            )
            (line as NSString).draw(
                with: row,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes,
                context: nil
            )
        }
    }

    /// 在横向平铺下把所有指标放在同一行，按自然宽度从左到右依次绘制。
    /// 面板被屏幕宽度收窄时按同一比例压缩各列宽度和间距，放不下的文字截断尾部。
    /// - Parameters:
    ///   - attributes: 所有指标共用的字体和文字颜色。
    private func drawHorizontally(attributes: [NSAttributedString.Key: Any]) {
        let available = max(0, bounds.width - 2 * horizontalPadding)
        let widths = lines.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
        let spacing = CGFloat(max(0, lines.count - 1)) * itemSpacing
        let naturalWidth = widths.reduce(0, +) + spacing
        let scale = naturalWidth > 0 ? min(1, available / naturalWidth) : 1
        var x = horizontalPadding
        for (index, line) in lines.enumerated() {
            let width = widths[index] * scale
            let column = NSRect(
                x: x,
                y: verticalPadding,
                width: width,
                height: lineHeight
            )
            (line as NSString).draw(
                with: column,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes,
                context: nil
            )
            x += width + (index < lines.count - 1 ? itemSpacing * scale : 0)
        }
    }
}

/// 在游戏模式设置中编辑浮层的监测指标、位置和显示器。
@MainActor
struct GameMonitorSettingsView: View {
    /// 与监测流程共用同一份设置，改变设置后可以同步更新浮层。
    @ObservedObject var monitor: GameMonitor

    /// 单独开关监控浮层，关闭时也可以编辑指标和显示位置。
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("显示监控浮层", isOn: $monitor.isEnabled)
                    .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 5) {
                    Text("显示内容")
                    HStack(spacing: 16) {
                        ForEach(GameMonitorMetric.allCases) { metric in
                            Toggle(metric.title, isOn: metricSelection(metric))
                                .toggleStyle(.checkbox)
                                .disabled(metric == .fps && !monitor.supportsFPS && !monitor.metrics.contains(.fps))
                        }
                    }
                }

                Picker("屏幕位置", selection: $monitor.corner) {
                    ForEach(GameMonitorCorner.allCases) { corner in
                        Text(corner.title).tag(corner)
                    }
                }
                .pickerStyle(.segmented)

                Picker("展示方式", selection: $monitor.layout) {
                    ForEach(GameMonitorLayout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Slider(value: $monitor.fontSize, in: 10...24, step: 1) {
                        Text("字号")
                    }
                    Text("\(monitor.fontSize, format: .number.precision(.fractionLength(0))) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    Slider(value: $monitor.transparency, in: GameMonitor.transparencyRange, step: 0.05) {
                        Text("透明度")
                    }
                    Text(monitor.transparency, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36, alignment: .trailing)
                }

                Picker("显示器", selection: $monitor.preferredDisplayID) {
                    Text("自动（优先跟随游戏）").tag(nil as String?)
                    ForEach(monitor.availableDisplays) { display in
                        Text(display.name).tag(Optional(display.id))
                    }
                    if let selected = monitor.preferredDisplayID,
                       !monitor.availableDisplays.contains(where: { $0.id == selected }) {
                        Text("所选显示器（当前不可单独定位）").tag(Optional(selected))
                    }
                }

                Text(monitor.supportsFPS
                    ? "收到前台游戏的 Metal 帧率后显示浮层，帧率不可用时隐藏。勾选项只决定显示哪些指标。"
                    : "当前系统无法读取游戏 FPS，浮层无法显示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Label("游戏监控", systemImage: "chart.bar")
                .font(.callout.weight(.semibold))
        }
    }

    /// 从指标集合读取勾选状态，切换时只编辑对应的指标。
    private func metricSelection(_ metric: GameMonitorMetric) -> Binding<Bool> {
        Binding(
            get: { monitor.metrics.contains(metric) },
            set: { enabled in
                if enabled {
                    monitor.metrics.insert(metric)
                } else {
                    monitor.metrics.remove(metric)
                }
            }
        )
    }
}
