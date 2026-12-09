import AppKit // 使用系统手柄符号、字体和菜单栏模板图像。

/// 将手柄或切换中的沙漏与当前游戏模式的文字角标绘制在同一张菜单栏图像上。
enum GameModeStatusIcon { // 集中维护图标尺寸和角标位置。
    /// 按当前会话状态绘制 On 或 Off，切换期间只把主符号换成沙漏。
    static func image(isEnabled: Bool, isSwitching: Bool) -> NSImage { // 每次刷新都使用同一尺寸，确保菜单栏位置稳定。
        let name = isSwitching ? "hourglass" : (isEnabled ? "gamecontroller.fill" : "gamecontroller") // 保留手柄和沙漏的原有含义。
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration( // 使用系统矢量符号以适配不同屏幕倍率。
            .init(pointSize: 14, weight: .medium)) // 给手柄留出足够空间展示按键。
        let label = NSAttributedString(string: isEnabled ? "On" : "Off", attributes: [ // 角标只跟随实际游戏模式。
            .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.black // 小字号使用粗体，便于在菜单栏辨认。
        ]) // 文字颜色用于生成字形蒙版。
        let image = NSImage(size: NSSize(width: 36, height: 20), flipped: false) { bounds in // 在系统请求的分辨率上绘制。
            guard let context = NSGraphicsContext.current?.cgContext else { return false } // 绘图上下文不可用时告知系统。
            if let symbol { // 主符号与角标分别绘制。
                symbol.draw(at: NSPoint(x: round((24 - symbol.size.width) / 2), y: bounds.maxY - symbol.size.height), // 将手柄和较窄的沙漏都居中放在左上方。
                            from: .zero, operation: .sourceOver, fraction: 1) // 保持系统符号的原始宽高比。
            } // 主符号绘制完毕后再叠加角标。
            let badge = NSRect(x: bounds.maxX - 19, y: 0, width: 19, height: 11) // 固定右下角位置，两个状态共用相同底形。
            context.saveGState() // 保存调用方的混合模式和绘图颜色。
            context.setBlendMode(.clear) // 在手柄和角标重叠处留出透明间隙。
            NSBezierPath(roundedRect: badge.insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4).fill() // 用一圈留白分隔两个轮廓。
            context.setBlendMode(.normal) // 恢复普通填充以绘制角标底形。
            NSColor.black.setFill() // 模板图像只使用不透明度，实际颜色由菜单栏决定。
            NSBezierPath(roundedRect: badge, xRadius: 3, yRadius: 3).fill() // 填满角标以衬托镂空的字形。
            context.setBlendMode(.destinationOut) // 从角标中扣除文字，使字形在浅色和深色菜单栏都清晰。
            let size = label.size() // 根据实际字宽分别对齐 On 和 Off。
            label.draw(at: NSPoint(x: round(badge.midX - size.width / 2), y: round(badge.midY - size.height / 2))) // 将文字居中并对齐点坐标。
            context.restoreGState() // 还原绘制此图像之前的上下文。
            return true // 通知系统模板已绘制完成。
        } // 绘图闭包可在屏幕倍率变化时重新执行。
        image.isTemplate = true // 跟随菜单栏外观及按钮高亮自动着色。
        return image // 将手柄和角标作为一个可点击的图标交给菜单栏。
    } // 完成当前状态的图像构建。
} // 菜单栏图标定义结束。
