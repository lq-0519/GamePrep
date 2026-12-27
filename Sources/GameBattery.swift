import Foundation
import ObjectiveC

/// 一次游戏模式临时调整充电上限前的原始状态，用于退出游戏模式或跨天后恢复系统设置。
private struct ChargeLimitSnapshot: Codable {
    /// 调整前系统的充电上限百分比，例如 90。
    let originalLimit: Int
    /// 设置 100% 时所在的本地日期，格式为 yyyy-MM-dd，用于判断是否已经进入第二天。
    let activatedDayKey: String
    /// 设置 100% 的时间，保留用于排查问题。
    let activatedAt: Date
}

/// 负责在游戏模式期间临时把系统充电上限提高到 100%，并在退出游戏模式或跨天后恢复原值。
@MainActor
enum GameBattery {
    /// 保存原始充电上限快照的偏好设置键。
    private static let snapshotKey = "gamePrepChargeLimitSnapshot"
    /// 保存快照和读取偏好设置使用的本机存储。
    private static let defaults = UserDefaults.standard
    /// 传给系统客户端的应用标识，便于系统日志区分调用来源。
    private static let clientName = "GamePrep"
    /// 通过系统 PowerUI 私有框架创建的一次性客户端，读取或设置系统充电上限。
    private static let client: AnyObject? = makeClient()

    /// 进入游戏模式时调用：把低于 100% 的系统充电上限临时调整为 100%，并保存原值用于恢复。
    /// - Returns: 调整、跳过或失败的结果说明。
    static func enterGameMode() -> StepResult {
        // 跨天后残留的快照先恢复，避免把上一次的 100% 误记成这次的原值。
        if let snapshot = loadSnapshot(), snapshot.activatedDayKey != currentDayKey() {
            let restored = restore(snapshot)
            if !restored.succeeded && restored.skipped != true { return restored }
        }
        guard let client, let supported = boolMethod(client, "isMCLSupported"), supported else {
            return .skipped("当前 Mac 不支持设置充电上限。")
        }
        let current = readLimit(client)
        if let error = current.error {
            return StepResult(succeeded: false, message: "读取充电上限失败：\(error)")
        }
        guard let limit = current.limit else {
            return StepResult(succeeded: false, message: "读取充电上限失败：系统没有返回有效数值。")
        }
        // 系统未开启充电上限时默认就会充满，无需修改，也不能把 0 当成要恢复的原值。
        if limit <= 0 {
            return .skipped("未开启充电上限，系统默认充电到 100%。")
        }
        if limit >= 100 {
            if let snapshot = loadSnapshot(), snapshot.activatedDayKey == currentDayKey() {
                return StepResult(succeeded: true, message: "充电上限已为 100%，退出游戏模式或跨天后恢复为 \(snapshot.originalLimit)%。")
            }
            return .skipped("充电上限已为 100%，无需调整。")
        }
        // 同一天重复进入时沿用此前保存的原值，避免恢复记录被 100% 覆盖。
        let originalLimit = loadSnapshot()?.originalLimit ?? limit
        guard (1...99).contains(originalLimit) else {
            return StepResult(succeeded: false, message: "原充电上限 \(originalLimit)% 不在可恢复范围内。")
        }
        if let error = setLimit(client, to: 100) {
            return StepResult(succeeded: false, message: "设置充电上限为 100% 失败：\(error)")
        }
        let confirmed = readLimit(client)
        if let error = confirmed.error {
            return StepResult(succeeded: false, message: "回读充电上限失败：\(error)")
        }
        guard confirmed.limit == 100 else {
            let value = confirmed.limit.map(String.init) ?? "未知"
            return StepResult(succeeded: false, message: "设置充电上限后回读为 \(value)%，未达到 100%。")
        }
        saveSnapshot(ChargeLimitSnapshot(originalLimit: originalLimit, activatedDayKey: currentDayKey(), activatedAt: Date()))
        return StepResult(succeeded: true, message: "充电上限已从 \(originalLimit)% 临时调整为 100%，退出游戏模式或跨天后恢复。")
    }

    /// 退出游戏模式时调用：读取持久化快照并把充电上限恢复为进入前的系统原值。
    /// - Returns: 恢复、跳过或失败的结果说明。
    static func exitGameMode() -> StepResult {
        guard let snapshot = loadSnapshot() else {
            return .skipped("充电上限未被本次游戏模式修改。")
        }
        return restore(snapshot)
    }

    /// 检查是否存在跨天或已退出游戏模式但尚未恢复的记录，在启动、定时器和系统唤醒时调用。
    /// - Parameter gameModeEnabled: 当前游戏模式是否仍处于开启状态；开启且仍是当天时保持 100%。
    /// - Returns: 实际执行了恢复操作时返回步骤结果，不需要恢复时返回 nil。
    static func restoreIfNeeded(gameModeEnabled: Bool) -> StepResult? {
        guard let snapshot = loadSnapshot() else { return nil }
        let sameDay = snapshot.activatedDayKey == currentDayKey()
        guard !gameModeEnabled || !sameDay else { return nil }
        return restore(snapshot)
    }

    /// 计算下一次需要恢复的时间，仅在存在待恢复快照时供一次性定时器预约，避免常驻轮询。
    /// - Parameter now: 用于判断预约时间是否已经过去的当前时间。
    /// - Returns: 下一次本地零点；没有待恢复记录时为 nil，恢复时间已过时返回五分钟后的重试时间。
    static func nextRestoreDate(now: Date = Date()) -> Date? {
        guard let snapshot = loadSnapshot() else { return nil }
        let dayStart = Calendar.current.startOfDay(for: snapshot.activatedAt)
        guard let nextDayStart = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
        if nextDayStart > now { return nextDayStart }
        return now.addingTimeInterval(300)
    }

    /// 把充电上限恢复为快照中的原值；恢复成功后清除快照，用户手动修改过时保留用户设置并清理记录。
    /// - Parameter snapshot: 进入游戏模式前保存的原始充电上限快照。
    /// - Returns: 恢复、跳过或失败的结果说明。
    private static func restore(_ snapshot: ChargeLimitSnapshot) -> StepResult {
        guard let client, let supported = boolMethod(client, "isMCLSupported"), supported else {
            return StepResult(succeeded: false, message: "当前 Mac 不支持设置充电上限，无法恢复为 \(snapshot.originalLimit)%。")
        }
        let current = readLimit(client)
        if let error = current.error {
            return StepResult(succeeded: false, message: "读取充电上限失败，无法恢复：\(error)")
        }
        guard let limit = current.limit else {
            return StepResult(succeeded: false, message: "读取充电上限失败：系统没有返回有效数值。")
        }
        // 用户手动改过上限或系统已经恢复时，不覆盖用户设置，只清理恢复记录。
        guard limit == 100 else {
            clearSnapshot()
            return .skipped("当前充电上限已为 \(limit)%，保留现有设置并清除恢复记录。")
        }
        if let error = setLimit(client, to: snapshot.originalLimit) {
            return StepResult(succeeded: false, message: "恢复充电上限为 \(snapshot.originalLimit)% 失败：\(error)")
        }
        let confirmed = readLimit(client)
        if let error = confirmed.error {
            return StepResult(succeeded: false, message: "恢复后回读充电上限失败：\(error)")
        }
        guard confirmed.limit == snapshot.originalLimit else {
            let value = confirmed.limit.map(String.init) ?? "未知"
            return StepResult(succeeded: false, message: "恢复后回读为 \(value)%，未达到 \(snapshot.originalLimit)%。")
        }
        clearSnapshot()
        return StepResult(succeeded: true, message: "充电上限已恢复为 \(snapshot.originalLimit)%。")
    }

    /// 加载系统 PowerUI 私有框架并创建充电上限客户端；系统不支持或加载失败时返回 nil。
    /// - Returns: 可调用充电上限读写方法的系统客户端对象。
    private static func makeClient() -> AnyObject? {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") else { return nil }
        let allocSelector = NSSelectorFromString("alloc")
        let initSelector = NSSelectorFromString("initWithClientName:")
        guard let allocIMP = class_getMethodImplementation(object_getClass(cls), allocSelector),
              let initIMP = class_getMethodImplementation(cls, initSelector) else { return nil }
        typealias AllocFunction = @convention(c) (AnyObject, Selector) -> AnyObject
        typealias InitFunction = @convention(c) (AnyObject, Selector, NSString) -> AnyObject
        let allocated = unsafeBitCast(allocIMP, to: AllocFunction.self)(cls, allocSelector)
        return unsafeBitCast(initIMP, to: InitFunction.self)(allocated, initSelector, clientName as NSString)
    }

    /// 调用返回布尔值的无参 Objective-C 方法，方法不存在时返回 nil。
    /// - Parameters:
    ///   - client: 系统充电上限客户端对象。
    ///   - selectorName: 要调用的无参方法名。
    /// - Returns: 方法返回的布尔值，对应接口不存在时为 nil。
    private static func boolMethod(_ client: AnyObject, _ selectorName: String) -> Bool? {
        let selector = NSSelectorFromString(selectorName)
        guard let cls = object_getClass(client),
              let imp = class_getMethodImplementation(cls, selector) else { return nil }
        typealias Function = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(imp, to: Function.self)(client, selector)
    }

    /// 读取当前系统充电上限，读取失败时附带系统返回的错误说明。
    /// - Parameter client: 系统充电上限客户端对象。
    /// - Returns: 充电上限百分比以及可能存在的错误信息。
    private static func readLimit(_ client: AnyObject) -> (limit: Int?, error: String?) {
        let selector = NSSelectorFromString("getMCLLimitWithError:")
        guard let cls = object_getClass(client),
              let imp = class_getMethodImplementation(cls, selector) else {
            return (nil, "系统未提供读取充电上限的接口。")
        }
        typealias Function = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UInt8
        var errorPointer: UnsafeMutableRawPointer?
        let value = unsafeBitCast(imp, to: Function.self)(client, selector, &errorPointer)
        if let error = errorDescription(errorPointer) { return (nil, error) }
        return (Int(value), nil)
    }

    /// 把系统充电上限设置为指定百分比，成功时返回 nil，否则返回系统或接口的错误说明。
    /// - Parameters:
    ///   - client: 系统充电上限客户端对象。
    ///   - limit: 目标充电上限百分比，范围为 1 到 100。
    /// - Returns: 失败时的错误说明，成功时为 nil。
    private static func setLimit(_ client: AnyObject, to limit: Int) -> String? {
        guard (1...100).contains(limit) else { return "充电上限 \(limit)% 不在有效范围内。" }
        let selector = NSSelectorFromString("setMCLLimit:error:")
        guard let cls = object_getClass(client),
              let imp = class_getMethodImplementation(cls, selector) else {
            return "系统未提供设置充电上限的接口。"
        }
        typealias Function = @convention(c) (AnyObject, Selector, UInt8, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Bool
        var errorPointer: UnsafeMutableRawPointer?
        let succeeded = unsafeBitCast(imp, to: Function.self)(client, selector, UInt8(limit), &errorPointer)
        if let error = errorDescription(errorPointer) { return error }
        return succeeded ? nil : "系统拒绝修改充电上限。"
    }

    /// 把 Objective-C 接口写回的错误对象转换为可读的中文提示。
    /// - Parameter pointer: 系统接口通过出参写回的 NSError 对象指针。
    /// - Returns: 可读的错误说明，没有错误时为 nil。
    private static func errorDescription(_ pointer: UnsafeMutableRawPointer?) -> String? {
        guard let pointer else { return nil }
        let object = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        if let error = object as? NSError { return error.localizedDescription }
        return String(describing: object)
    }

    /// 把快照编码后写入本机偏好设置，供退出游戏模式或重启后恢复使用。
    /// - Parameter snapshot: 需要保存的充电上限快照。
    private static func saveSnapshot(_ snapshot: ChargeLimitSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    /// 读取上次进入游戏模式时保存的充电上限快照。
    /// - Returns: 已保存的快照，不存在或内容损坏时返回 nil。
    private static func loadSnapshot() -> ChargeLimitSnapshot? {
        guard let data = defaults.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(ChargeLimitSnapshot.self, from: data)
    }

    /// 清除充电上限快照，表示当前没有等待恢复的临时上限。
    private static func clearSnapshot() {
        defaults.removeObject(forKey: snapshotKey)
    }

    /// 按本机时区生成 yyyy-MM-dd 日期键，用于判断快照是否已经跨天。
    /// - Parameter date: 需要生成日期键的时间，默认使用当前时间。
    /// - Returns: 当前时区下对应的日期字符串。
    private static func currentDayKey(for date: Date = Date()) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}
