import Foundation

public struct CommandResult: Sendable {
    public let code: Int32
    public let output: String
    public let timedOut: Bool
}
/// Called off the main actor. Read while running so a full pipe cannot deadlock a command.
public enum ProcessRunner {
    public static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = env["NVM_BIN"].map { [$0] } ?? []
        env["PATH"] = (nvm + ["/opt/homebrew/bin", "/usr/local/bin", home + "/.cargo/bin", home + "/go/bin", home + "/.bun/bin", env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["CI"] = "1"
        return env
    }
    public static func which(_ name: String) -> String? {
        guard !name.contains("/"), !name.isEmpty else { return nil }
        return (environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public static func run(_ executable: String, _ arguments: [String], cwd: String? = nil, timeout: TimeInterval = 120, onOutput: (@Sendable (String) -> Void)? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        var data = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            onOutput?(String(decoding: chunk, as: UTF8.self))
        }
        process.waitUntilExit()
        deadline.cancel()
        return CommandResult(code: process.terminationStatus, output: String(decoding: data, as: UTF8.self), timedOut: process.terminationReason == .uncaughtSignal)
    }
    static func capture(_ tool: String, _ args: [String]) -> String? {
        guard let bin = which(tool), let result = try? run(bin, args), result.code == 0 else { return nil }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Cách Scanner tìm và gọi CLI. Mặc định dùng máy thật; test thay bằng bản giả.
public struct ToolEnvironment: Sendable {
    public var which: @Sendable (String) -> String?
    /// Chạy một CLI để lấy thông tin (vd `ollama list`) — không ghi/xóa gì. nil nếu lỗi.
    public var output: @Sendable (_ executable: String, _ arguments: [String]) -> String?
    public init(which: @escaping @Sendable (String) -> String?, output: @escaping @Sendable (String, [String]) -> String?) {
        self.which = which; self.output = output
    }
    public static let system = ToolEnvironment(
        which: { name in
            if let found = ProcessRunner.which(name) { return found }
            // Ollama.app kèm CLI bên trong bundle khi người dùng chưa bấm "Install command line".
            let bundled = ["ollama": "/Applications/Ollama.app/Contents/Resources/ollama"][name]
            return bundled.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        },
        output: { path, args in
            guard let result = try? ProcessRunner.run(path, args, timeout: 60), result.code == 0 else { return nil }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        })
    public func capture(_ tool: String, _ args: [String]) -> String? { which(tool).flatMap { output($0, args) } }
}
