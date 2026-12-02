import Carbon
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

/// 集中处理游戏模式中的 Finder 窗口、系统输入源和输出音量操作。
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

    /// 在后台请求 Finder 关闭可关闭窗口，并回读结果。自动化等待不会占用界面线程。
    @MainActor
    static func closeFinderWindows() async -> StepResult {
        await Task.detached(priority: .userInitiated) {
            applyFinderWindowCleanup()
        }.value
    }

    /// 枚举 Finder 窗口并按稳定标识逐个关闭。无关闭按钮的窗口（包括桌面）会被跳过。
    /// 每次 Apple 事件和整个脚本都设有等待上限，遇到权限问题时保留独立的步骤结果。
    private static func applyFinderWindowCleanup() -> StepResult {
        let script = """
            on closeableWindowIDs()
                tell application id "com.apple.finder"
                    set windowIDs to {}
                    repeat with candidateRef in (get every window)
                        set candidate to contents of candidateRef
                        try
                            if (closeable of candidate) is true then set end of windowIDs to id of candidate
                        on error errorMessage number errorNumber
                            if errorNumber is not -1728 then error errorMessage number errorNumber
                        end try
                    end repeat
                    return windowIDs
                end tell
            end closeableWindowIDs

            with timeout of 4 seconds
                tell application id "com.apple.finder"
                    if it is not running then return "not-running"
                    set windowIDs to my closeableWindowIDs()
                    set countBefore to length of windowIDs
                    if countBefore is 0 then return "0:0:"
                    set closeError to ""
                    repeat with windowIDRef in windowIDs
                        set targetID to contents of windowIDRef
                        try
                            close window id targetID
                        on error errorMessage number errorNumber
                            if errorNumber is -1743 then error errorMessage number errorNumber
                            if errorNumber is not -1728 and closeError is "" then
                                set closeError to "系统错误 " & errorNumber & ": " & errorMessage
                            end if
                        end try
                    end repeat
                    if it is not running then return "not-running"
                    set countAfter to length of (my closeableWindowIDs())
                    return (countBefore as text) & ":" & (countAfter as text) & ":" & closeError
                end tell
            end timeout
            """
        let result: (status: Int32, reason: Process.TerminationReason, reply: String)
        do {
            result = try executeAppleScript(script, timeout: .seconds(30))
        } catch {
            return StepResult(succeeded: false, message: "无法启动 Finder 窗口清理（\(error.localizedDescription)）。")
        }

        guard result.status == 0 else {
            if result.reply.hasSuffix("(-1743)") {
                return StepResult(succeeded: false, message: "未获准控制 Finder。可在「系统设置 → 隐私与安全性 → 自动化」中允许 GamePrep 控制 Finder。")
            }
            if (result.reason == .uncaughtSignal && result.status == SIGTERM) || result.reply.hasSuffix("(-1712)") {
                return StepResult(succeeded: false, message: "等待 Finder 响应或自动化授权超时，无法确认窗口关闭结果。")
            }
            let detail = result.reply.isEmpty ? "系统错误 \(result.status)" : result.reply
            return StepResult(succeeded: false, message: "无法关闭或核对 Finder 窗口（\(detail)）。")
        }
        if result.reply == "not-running" {
            return StepResult(succeeded: true, message: "Finder 当前未运行。")
        }

        let fields = result.reply.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, let countBefore = Int(fields[0]), let remaining = Int(fields[1]) else {
            return StepResult(succeeded: false, message: "无法确认 Finder 窗口关闭结果。")
        }
        let detail = fields[2].isEmpty ? "" : "（\(fields[2])）"
        if remaining > 0 {
            return StepResult(succeeded: false, message: "Finder 仍有 \(remaining) 个可关闭窗口\(detail)。")
        }
        let message = countBefore == 0 ? "Finder 没有需要关闭的窗口。" : "Finder 可关闭的窗口已关闭\(detail)。"
        return StepResult(succeeded: true, message: message)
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
