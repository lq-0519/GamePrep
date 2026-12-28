import AppKit
import SwiftUI

/// 开启游戏模式前的二次确认弹窗内容。
/// 弹窗用图标展示即将彻底退出和仅关闭窗口的应用，并提供取消与确认两个操作。
struct GameModeConfirmationView: View {
    /// 确认后会被彻底退出的应用。
    private let quitApps: [AppEntry]
    /// 确认后只会关闭窗口、不会退出的应用。
    private let windowApps: [AppEntry]
    /// 本次开启游戏模式是否会执行关闭所有窗口的操作。
    private let closesWindows: Bool
    /// 用户点击取消时执行的回调，用于关闭弹窗且不改变游戏模式。
    private let onCancel: () -> Void
    /// 用户点击确认时执行的回调，用于关闭弹窗并开始开启游戏模式。
    private let onConfirm: () -> Void

    /// 创建二次确认弹窗内容。
    /// - Parameters:
    ///   - preview: 根据当前运行应用生成的退出与关闭窗口预览。
    ///   - onCancel: 用户取消开启时调用的回调。
    ///   - onConfirm: 用户确认开启时调用的回调。
    init(
        preview: GameModeConfirmationPreview,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        quitApps = preview.quitApps
        windowApps = preview.windowApps
        closesWindows = preview.closesWindows
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    /// 组合标题、应用图标分组和操作按钮，宽度固定为适合菜单栏弹窗的紧凑宽度。
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("是否开启游戏模式？")
                .font(.headline)
            Text(closesWindows ? "确认后会关闭所有已打开的窗口，并彻底退出未保留的应用。" : "确认后会彻底退出未保留的应用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if quitApps.isEmpty && windowApps.isEmpty {
                Text(closesWindows ? "当前没有需要关闭或退出的应用。" : "当前没有需要退出的应用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !quitApps.isEmpty {
                appSection(title: "将彻底退出", apps: quitApps)
            }
            if !windowApps.isEmpty {
                appSection(title: "仅关闭窗口，不会退出", apps: windowApps)
            }

            Divider()
            HStack(spacing: 8) {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("确认", action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    /// 展示一组只含应用图标的网格，悬停或辅助功能朗读时显示应用名称。
    /// - Parameters:
    ///   - title: 分组说明文字，例如“将彻底退出”。
    ///   - apps: 需要在该分组中展示图标的应用列表。
    /// - Returns: 带分组标题和可滚动图标网格的视图。
    private func appSection(title: String, apps: [AppEntry]) -> some View {
        let rowCount = (apps.count + 6) / 7
        let gridHeight = CGFloat(min(rowCount, 3) * 36 - 8)
        let columns = Array(
            repeating: GridItem(.fixed(28), spacing: 8, alignment: .leading),
            count: 7
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(apps) { app in
                        Image(nsImage: app.icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 28, height: 28)
                            .help(app.name)
                            .accessibilityLabel(app.name)
                    }
                }
            }
            .frame(height: max(gridHeight, 28))
        }
    }
}
