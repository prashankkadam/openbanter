import Foundation

/// Finds and runs the command-line programs the app relies on.
enum Tools {
    struct Result {
        let status: Int32
        let output: String
        let errorOutput: String
    }

    static let searchPaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.opencode/bin",
                "\(home)/.bun/bin", "\(home)/.npm-global/bin", "/usr/bin", "/bin"]
    }()

    /// An app opened from Finder does not get the terminal's PATH, so look in the usual places.
    static func find(_ name: String) -> String? {
        for directory in searchPaths {
            let path = "\(directory)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// `timeout` (seconds) stops a program that hangs; nil waits as long as it takes.
    static func run(_ path: String, _ arguments: [String], timeout: Double? = nil) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = searchPaths.joined(separator: ":")
                process.environment = environment
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { process.terminate() }
                    }
                }
                // Read before waiting so a chatty program cannot fill the pipe and hang.
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Result(
                    status: process.terminationStatus,
                    output: String(data: outData, encoding: .utf8) ?? "",
                    errorOutput: String(data: errData, encoding: .utf8) ?? ""
                ))
            }
        }
    }
}
