import Foundation

/// 按本机时区生成游戏模式使用的日期键，统一判断游戏模式会话和充电上限是否已经跨天。
enum LocalDayKey {
    /// 按本机时区生成 yyyy-MM-dd 格式的日期键，用于比较两个时间是否处在同一天。
    /// - Parameter date: 需要生成日期键的时间，默认使用当前时间。
    /// - Returns: 当前时区下对应的日期字符串。
    static func make(for date: Date = Date()) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}
