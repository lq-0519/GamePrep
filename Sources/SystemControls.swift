import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

/// 记录一项系统操作的最终结果，供设置页显示。
struct StepResult: Codable, Sendable {
    /// 系统回读的状态是否达到了本次操作的目标。
    let succeeded: Bool

    /// 面向用户的执行结果，失败时包含可以据此排查的信息。
    let message: String

    /// 设备不适用时显示为跳过。旧版本的执行记录没有这个字段，仍可正常读取。
    let skipped: Bool?

    /// 保存操作和回读结果。普通成功或失败沿用现有调用方式。
    init(succeeded: Bool, message: String, skipped: Bool? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.skipped = skipped
    }

    /// 记录不适用的操作，以便设置页说明原因且不显示为失败。
    static func skipped(_ message: String) -> StepResult {
        StepResult(succeeded: false, message: message, skipped: true)
    }
}

/// 集中处理游戏模式中的窗口关闭、系统输入源和输出音量操作。
enum SystemControls {
    /// 游戏使用 ABC，退出后选择豆包的拼音输入模式。系统切换需要具体模式的标识。
    enum KeyboardInput: String {
        /// macOS 自带的 ABC 键盘布局。
        case abc = "com.apple.keylayout.ABC"
        /// 豆包输入法可供系统直接选中的拼音模式。
        case doubao = "com.bytedance.inputmethod.doubaoime.pinyin"

        /// 用设置页中的名称说明本次选择和回读的结果。
        var name: String { self == .abc ? "ABC" : "豆包" }
    }

    /// 在已启用的输入源中选择指定布局或输入模式，并按标识回读核对。
    @MainActor
    static func selectInput(_ input: KeyboardInput) -> StepResult {
        let filter: [String: Any] = [
            kTISPropertyInputSourceID as String: input.rawValue,
            kTISPropertyInputSourceIsSelectCapable as String: true
        ]

        guard
            let sources = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue(),
            let source = (sources as NSArray as? [TISInputSource])?.first
        else {
            return StepResult(succeeded: false, message: "\(input.name) 输入法不可用，请在系统键盘设置中启用它。")
        }

        let status = TISSelectInputSource(source)
        guard status == noErr else {
            return StepResult(succeeded: false, message: "切换到\(input.name)失败（系统错误 \(status)）。")
        }

        guard
            let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let identifier = TISGetInputSourceProperty(current, kTISPropertyInputSourceID),
            Unmanaged<CFString>.fromOpaque(identifier).takeUnretainedValue() as String == input.rawValue
        else {
            return StepResult(succeeded: false, message: "系统当前输入源未切换到\(input.name)。")
        }

        return StepResult(succeeded: true, message: "输入法已切换到\(input.name)。")
    }

    /// 开启时将输出音量设为 50% 并解除静音，退出时只设置输出静音开关。
    @MainActor
    static func setOutputVolume(muted: Bool) async -> StepResult {
        await Task.detached(priority: .userInitiated) {
            applyOutputVolume(muted: muted)
        }.value
    }

    /// 读取当前拥有普通窗口（图层 0）的进程标识，用于二次确认时筛出只会关闭窗口的应用。
    /// - Returns: 拥有至少一个尺寸有效普通窗口的进程标识集合，不包含桌面元素。
    static func processIdentifiersWithOpenWindows() -> Set<pid_t> {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return [] }
        var pids = Set<pid_t>()
        for info in infoList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? Int,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  bounds.width >= 40, bounds.height >= 40 else { continue }
            pids.insert(pid_t(ownerPID))
        }
        return pids
    }

    /// 关闭指定应用的所有窗口，操作等价于点击每个窗口左上角的关闭按钮，不会退出应用。
    /// - Parameter applications: 需要关闭窗口的进程标识及显示名称，由主线程枚举后传入。
    /// - Returns: 窗口关闭数量、跳过和失败情况的回读结果。
    @MainActor
    static func closeOpenWindows(in applications: [(pid: pid_t, name: String)]) async -> StepResult {
        guard !applications.isEmpty else {
            return StepResult(succeeded: true, message: "当前没有需要关闭的窗口。")
        }
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) else {
            return StepResult(
                succeeded: false,
                message: "未获准控制其他窗口。请在「系统设置 → 隐私与安全性 → 辅助功能」中允许 GamePrep，之后再次开启游戏模式即可关闭窗口。"
            )
        }
        return await Task.detached(priority: .userInitiated) {
            applyWindowCleanup(applications: applications)
        }.value
    }

    /// 通过辅助功能接口枚举各应用窗口并按下关闭按钮，无关闭按钮的窗口直接跳过。
    /// - Parameter applications: 需要关闭窗口的进程标识及显示名称。
    /// - Returns: 汇总后的窗口关闭结果。
    private static func applyWindowCleanup(applications: [(pid: pid_t, name: String)]) -> StepResult {
        var closedCount = 0
        var skippedCount = 0
        var failedCount = 0
        var unresponsiveApps = [String]()
        for application in applications {
            let appElement = AXUIElementCreateApplication(application.pid)
            AXUIElementSetMessagingTimeout(appElement, 1.0)
            var windowsValue: CFTypeRef?
            let windowsResult = AXUIElementCopyAttributeValue(
                appElement, kAXWindowsAttribute as CFString, &windowsValue
            )
            if windowsResult == .cannotComplete {
                unresponsiveApps.append(application.name)
                continue
            }
            guard windowsResult == .success, let windows = windowsValue as? [AXUIElement] else { continue }
            for window in windows {
                var closeButtonValue: CFTypeRef?
                let buttonResult = AXUIElementCopyAttributeValue(
                    window, kAXCloseButtonAttribute as CFString, &closeButtonValue
                )
                guard buttonResult == .success, let closeButtonValue else {
                    skippedCount += 1
                    continue
                }
                let closeButton = closeButtonValue as! AXUIElement
                let pressResult = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
                if pressResult == .success {
                    closedCount += 1
                } else {
                    failedCount += 1
                }
            }
        }
        if closedCount == 0 && skippedCount == 0 && failedCount == 0 && unresponsiveApps.isEmpty {
            return StepResult(succeeded: true, message: "当前没有需要关闭的窗口。")
        }
        var parts = [String]()
        if closedCount > 0 { parts.append("已关闭 \(closedCount) 个窗口") }
        if skippedCount > 0 { parts.append("跳过 \(skippedCount) 个无关闭按钮的窗口") }
        if failedCount > 0 { parts.append("\(failedCount) 个窗口关闭失败") }
        if !unresponsiveApps.isEmpty {
            parts.append("\(unresponsiveApps.joined(separator: "、")) 未响应")
        }
        return StepResult(
            succeeded: failedCount == 0 && unresponsiveApps.isEmpty,
            message: parts.joined(separator: "，") + "。"
        )
    }

    /// 在后台调用系统音量指令并收集输出，让菜单栏和设置窗口保持响应。
    private static func applyOutputVolume(muted: Bool) -> StepResult {
        let command = muted ? "set volume output muted true" : "set volume output volume 50 output muted false"
        let script = """
            \(command)
            set audioSettings to get volume settings
            return (output volume of audioSettings as text) & ":" & (output muted of audioSettings as text)
            """
        let result: (status: Int32, reason: Process.TerminationReason, reply: String)
        do {
            result = try executeAppleScript(script, timeout: .seconds(6))
        } catch {
            return StepResult(succeeded: false, message: "无法启动系统音量设置（\(error.localizedDescription)）。")
        }

        guard result.status == 0 else {
            let detail = result.reply.isEmpty ? "系统错误 \(result.status)" : result.reply
            return StepResult(succeeded: false, message: "无法设置当前输出设备的音量（\(detail)）。")
        }

        let fields = result.reply.split(separator: ":", omittingEmptySubsequences: false)
        if muted {
            guard fields.count == 2, fields[1] == "true" else {
                return StepResult(succeeded: false, message: "系统未确认当前输出设备已静音，外接设备可能需要单独调节。")
            }
            return StepResult(succeeded: true, message: "当前声音输出已静音。")
        }
        guard fields.count == 2, let volume = Int(fields[0]) else {
            return StepResult(succeeded: false, message: "当前输出设备未报告系统音量，可能需要通过设备调节。")
        }

        guard volume == 50, fields[1] == "false" else {
            let muteDescription = fields[1] == "true" ? "，当前仍为静音" : ""
            return StepResult(succeeded: false, message: "目标音量为 50%，系统报告为 \(volume)%\(muteDescription)。")
        }

        return StepResult(succeeded: true, message: "输出音量已设为 50%。")
    }

    /// 合并并持续读取脚本的输出与错误，避免进程因输出管道写满而阻塞。
    /// 指定总时限时只终止本次 osascript 子进程，避免等待权限提示影响游戏模式完成。
    private static func executeAppleScript(
        _ script: String, timeout: DispatchTimeInterval? = nil
    ) throws -> (status: Int32, reason: Process.TerminationReason, reply: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = output
        process.standardError = output
        try process.run()

        let watchdog = timeout.map { interval in
            let work = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + interval, execute: work)
            return work
        }
        defer { watchdog?.cancel() }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let reply = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, process.terminationReason, reply)
    }
}
