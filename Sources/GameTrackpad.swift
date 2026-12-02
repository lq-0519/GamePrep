import Foundation
import IOKit
import IOKit.hidsystem

/// 仅调整触控板的跟踪速度，同时维护当前生效的 HID 参数和系统设置中的持久化值。
enum GameTrackpad {
    /// macOS 跟踪速度滑杆从慢到快的第 8 档。
    private static let gameSpeed = 2.0
    /// HID 系统按设备类型区分加速度；这个键只控制触控板指针。
    private static let accelerationKey = "HIDTrackpadAcceleration" as CFString
    /// 系统设置用于保存跟踪速度的当前用户全局偏好。
    private static let preferenceKey = "com.apple.trackpad.scaling" as CFString
    /// 在改动系统前保存原值，直到退出游戏模式并成功回读后才删除。
    private static let snapshotKey = "gamePrepOriginalTrackpadSpeed"

    /// 记录实际生效的速度以及原有系统偏好。系统使用默认值时，退出后也应恢复为未显式配置。
    private struct Speed: Codable {
        /// 输入设备当前实际使用的跟踪速度。
        let live: Double
        /// 当前用户显式保存的速度，缺省时为 nil。
        let preference: Double?
    }

    /// 开启时先备份再设为固定档位，关闭时精确恢复。中途退出或恢复失败都会保留原备份。
    static func setGameMode(_ enabled: Bool) -> StepResult {
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: snapshotKey)
        if !enabled && saved == nil { return .skipped("本次没有需要恢复的触控板速度。") }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != IO_OBJECT_NULL else {
            return StepResult(succeeded: false, message: "找不到系统输入设备服务，无法调整触控板速度。")
        }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        let status = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        guard status == KERN_SUCCESS else {
            return StepResult(succeeded: false, message: "无法打开触控板设置（系统错误 \(status)）。")
        }
        defer { IOServiceClose(connection) }

        var current = 0.0
        guard IOHIDGetAccelerationWithKey(connection, accelerationKey, &current) == KERN_SUCCESS, current.isFinite else {
            return StepResult(succeeded: false, message: "无法读取当前触控板速度。")
        }
        let target: Speed
        if enabled {
            if saved == nil {
                let original = Speed(live: current, preference: preferredSpeed())
                guard let data = try? PropertyListEncoder().encode(original) else {
                    return StepResult(succeeded: false, message: "无法保存进入游戏前的触控板速度。")
                }
                defaults.set(data, forKey: snapshotKey)
            }
            guard defaults.synchronize() else {
                return StepResult(succeeded: false, message: "无法写入触控板速度备份，本次跳过调整。")
            }
            target = Speed(live: gameSpeed, preference: gameSpeed)
        } else {
            guard let saved, let original = try? PropertyListDecoder().decode(Speed.self, from: saved) else {
                return StepResult(succeeded: false, message: "无法读取进入游戏前保存的触控板速度。")
            }
            target = original
        }

        if current != target.live {
            let written = IOHIDSetAccelerationWithKey(connection, accelerationKey, target.live)
            guard written == KERN_SUCCESS else {
                return StepResult(succeeded: false, message: "无法调整触控板速度（系统错误 \(written)）。")
            }
        }
        if preferredSpeed() != target.preference {
            CFPreferencesSetValue(preferenceKey, target.preference.map { NSNumber(value: $0) },
                                  kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              preferredSpeed() == target.preference,
              IOHIDGetAccelerationWithKey(connection, accelerationKey, &current) == KERN_SUCCESS, current == target.live else {
            return StepResult(succeeded: false, message: "系统未确认目标触控板速度，已保留原速度备份。")
        }
        if enabled { return StepResult(succeeded: true, message: "触控板速度已设为第 8 档（2.0）。") }
        defaults.removeObject(forKey: snapshotKey)
        return StepResult(succeeded: true, message: "触控板速度已恢复到开启前的 \(target.live)。")
    }

    /// 读取用户全局偏好原值，区分使用系统默认值和显式设置为零。
    private static func preferredSpeed() -> Double? {
        let value = CFPreferencesCopyValue(preferenceKey, kCFPreferencesAnyApplication,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? NSNumber)?.doubleValue
    }
}
