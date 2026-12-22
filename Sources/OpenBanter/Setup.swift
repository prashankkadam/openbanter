import AppKit
import CryptoKit
import Foundation

/// The coding assistants the app knows about.
enum Assistant: String, CaseIterable, Identifiable {
    case openCode, claudeCode, codex, gemini

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openCode: return "OpenCode"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        }
    }

    /// The name of its command-line program.
    var command: String {
        switch self {
        case .openCode: return "opencode"
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        }
    }

    /// Whether the app can hold conversations through it today.
    var supported: Bool { self == .openCode || self == .claudeCode }

    /// The assistant's own official installer. Shown to the person before it runs.
    var installCommand: String? {
        switch self {
        case .openCode: return "curl -fsSL https://opencode.ai/install | bash"
        case .claudeCode: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex, .gemini: return nil
        }
    }

    var summary: String {
        switch self {
        case .openCode: return "The default. Runs every model you set up in it."
        case .claudeCode: return "Optional. Lets Claude models run through the Claude Code program on this Mac."
        case .codex, .gemini: return "Not supported yet. The guide explains how to connect it."
        }
    }
}

/// The speech-to-text model file: where it lives and where it comes from.
enum SpeechModel {
    static let fileName = "ggml-large-v3-turbo-q5_0.bin"
    static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!
    static let bytes: Int64 = 574_041_195
    static let sha256 = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"

    /// Where people who installed whisper by hand usually keep it.
    static var sharedPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/whisper-cpp/\(fileName)").path
    }

    /// Where the app puts the copy it downloads itself.
    static var ownPath: String {
        Setup.supportFolder.appendingPathComponent("models/\(fileName)").path
    }

    static var path: String {
        FileManager.default.fileExists(atPath: sharedPath) ? sharedPath : ownPath
    }

    static var isReady: Bool { FileManager.default.fileExists(atPath: path) }
}

/// Downloads one large file, reporting progress, and checks it arrived intact.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var progress: ((Double) -> Void)?
    private var destination = URL(fileURLWithPath: "/dev/null")
    private var expectedHash: String?
    private var task: URLSessionDownloadTask?
    private(set) var failure: String?

    func fetch(_ source: URL, to destination: URL, sha256: String?, progress: @escaping (Double) -> Void) async -> Bool {
        self.destination = destination
        self.expectedHash = sha256
        self.progress = progress
        failure = nil
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let task = session.downloadTask(with: source)
            self.task = task
            task.resume()
        }
    }

    func cancel() { task?.cancel() }

    private func finish(_ ok: Bool, _ why: String? = nil) {
        if !ok { failure = why }
        continuation?.resume(returning: ok)
        continuation = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(false, "The download server answered \(http.statusCode).")
            return
        }
        if let expectedHash, Downloader.sha256(of: location) != expectedHash {
            finish(false, "The downloaded file did not match what was expected, so it was thrown away.")
            return
        }
        do {
            let files = FileManager.default
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.moveItem(at: location, to: destination)
            finish(true)
        } catch {
            finish(false, error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(false, (error as NSError).code == NSURLErrorCancelled ? "Cancelled." : error.localizedDescription) }
    }

    static func sha256(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 4 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// What is installed on this Mac, and the one-click installs for what is missing.
@MainActor
final class Setup: ObservableObject {
    nonisolated static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenBanter")
    }

    /// Where each assistant's program was found. Missing means not installed.
    @Published var found: [Assistant: String] = [:]
    @Published var checked = false

    /// The name of what is being installed right now, and what its installer has printed.
    @Published var installing: String?
    @Published var installLog = ""
    @Published var installProblem: String?

    /// The small local model that tidies your words and shortens replies. Assumed present until checked, so the banner does not flash.
    @Published var helperReady = true
    @Published var helperProgress: Double?
    @Published var helperStatus: String?

    @Published var speechModelReady = SpeechModel.isReady
    @Published var speechModelProgress: Double?
    @Published var speechModelProblem: String?

    /// Whether the natural voice service is answering; otherwise the Mac's own voice is used.
    @Published var naturalVoice = false

    @Published var hideHelperBanner = UserDefaults.standard.bool(forKey: "hide-helper-banner") {
        didSet { UserDefaults.standard.set(hideHelperBanner, forKey: "hide-helper-banner") }
    }
    @Published var hideClaudeBanner = UserDefaults.standard.bool(forKey: "hide-claude-banner") {
        didSet { UserDefaults.standard.set(hideClaudeBanner, forKey: "hide-claude-banner") }
    }

    private var downloader: Downloader?

    // MARK: - Looking around

    func refresh() async {
        var found: [Assistant: String] = [:]
        for assistant in Assistant.allCases {
            if let path = await Setup.locate(assistant.command) { found[assistant] = path }
        }
        self.found = found
        checked = true
        speechModelReady = SpeechModel.isReady
        let settings = VoiceSettings.load()
        helperReady = await LocalModel.isReady(settings: settings)
        naturalVoice = await Speaker.naturalVoiceAvailable(settings: settings)
    }

    /// The usual folders first; then ask the person's own shell, which knows about anything they added to their PATH.
    static func locate(_ command: String) async -> String? {
        if let path = Tools.find(command) { return path }
        guard command.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil,
              let result = try? await Tools.run("/bin/zsh", ["-ilc", "command -v \(command)"], timeout: 10)
        else { return nil }
        let path = result.output.split(separator: "\n").last.map(String.init) ?? ""
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    // MARK: - Installing an assistant

    /// Runs the assistant's own installer and reports whether its program is there afterwards.
    func install(_ assistant: Assistant) async -> Bool {
        guard let command = assistant.installCommand, installing == nil else { return false }
        let status = await runInstaller(named: assistant.name, command: command)
        await refresh()
        let ok = found[assistant] != nil
        if !ok {
            installProblem = status == 0
                ? "\(assistant.name)'s installer finished, but its program was not found afterwards."
                : "\(assistant.name)'s installer stopped with an error. Its output is shown in Settings."
        }
        return ok
    }

    /// Runs a shell command, collecting what it prints so the person can see it.
    func runInstaller(named name: String, command: String) async -> Int32 {
        installing = name
        installLog = "$ \(command)\n"
        installProblem = nil
        defer { installing = nil }
        return await Setup.stream("/bin/zsh", ["-lc", command]) { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                self.installLog += text
                if self.installLog.count > 20_000 { self.installLog = String(self.installLog.suffix(15_000)) }
            }
        }
    }

    nonisolated static func stream(_ path: String, _ arguments: [String], onOutput: @escaping (String) -> Void) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = Tools.searchPaths.joined(separator: ":")
                process.environment = environment
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    onOutput(error.localizedDescription + "\n")
                    continuation.resume(returning: -1)
                    return
                }
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    // Installers draw progress bars with colour codes and carriage returns; keep the words.
                    let text = (String(data: data, encoding: .utf8) ?? "")
                        .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
                        .replacingOccurrences(of: "\r", with: "\n")
                    onOutput(text)
                }
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus)
            }
        }
    }

    // MARK: - The speech model

    /// Downloads the speech-to-text model once. Returns whether it is ready.
    func downloadSpeechModel(from source: URL = SpeechModel.source, to path: String = SpeechModel.ownPath,
                             sha256: String? = SpeechModel.sha256) async -> Bool {
        if FileManager.default.fileExists(atPath: path) { return true }
        guard speechModelProgress == nil else { return false }
        speechModelProgress = 0
        speechModelProblem = nil
        let downloader = Downloader()
        self.downloader = downloader
        let ok = await downloader.fetch(source, to: URL(fileURLWithPath: path), sha256: sha256) { [weak self] fraction in
            Task { @MainActor in
                if self?.speechModelProgress != nil { self?.speechModelProgress = fraction }
            }
        }
        self.downloader = nil
        speechModelProgress = nil
        speechModelReady = SpeechModel.isReady
        if !ok { speechModelProblem = downloader.failure }
        Log.write("setup: speech model download \(ok ? "finished" : "failed: \(downloader.failure ?? "")")")
        return ok
    }

    func cancelSpeechModel() { downloader?.cancel() }

    // MARK: - The helper model

    private static let ollamaApp = "/Applications/Ollama.app"

    private func ollamaProgram() -> String? {
        if let path = Tools.find("ollama") { return path }
        let inside = Setup.ollamaApp + "/Contents/Resources/ollama"
        return FileManager.default.isExecutableFile(atPath: inside) ? inside : nil
    }

    private func ollamaAnswers() async -> Bool {
        var request = URLRequest(url: URL(string: "http://localhost:11434/api/version")!)
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Installs what is missing for the helper model: the Ollama program, its background service, and the model.
    func installHelper() async {
        guard helperProgress == nil, installing == nil else { return }
        let settings = VoiceSettings.load()
        guard settings.llmEndpoint.contains("localhost:11434") || settings.llmEndpoint.contains("127.0.0.1:11434") else {
            helperStatus = "Your settings point at a different model server (\(settings.llmEndpoint)). Add the model \(settings.llmModel) there."
            return
        }
        helperProgress = 0
        helperStatus = "Checking…"
        defer { helperProgress = nil }

        if ollamaProgram() == nil {
            guard let brew = Tools.find("brew") else {
                NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!)
                helperStatus = "Install Ollama from the page that just opened, then press Install again."
                return
            }
            helperStatus = "Installing Ollama…"
            let status = await runInstaller(named: "Ollama", command: "\"\(brew)\" install ollama")
            guard status == 0, ollamaProgram() != nil else {
                helperStatus = "Ollama could not be installed. The installer's output is shown in Settings."
                return
            }
        }

        if !(await ollamaAnswers()) {
            helperStatus = "Starting Ollama…"
            if FileManager.default.fileExists(atPath: Setup.ollamaApp) {
                _ = try? await Tools.run("/usr/bin/open", ["-ga", "Ollama"])
            } else if let brew = Tools.find("brew") {
                _ = try? await Tools.run(brew, ["services", "start", "ollama"], timeout: 60)
            }
            var up = false
            for _ in 0..<20 where !up {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                up = await ollamaAnswers()
            }
            guard up else {
                helperStatus = "Ollama is installed but did not start. Open the Ollama app, then press Install again."
                return
            }
        }

        helperStatus = "Downloading the helper model…"
        let problem = await pull(model: settings.llmModel)
        helperReady = await LocalModel.isReady(settings: settings)
        helperStatus = helperReady ? nil : (problem ?? "The helper model could not be downloaded.")
        Log.write("setup: helper model \(helperReady ? "ready" : "not ready")")
    }

    /// Asks Ollama to download a model, following its progress. Returns a problem, or nil.
    private func pull(model: String) async -> String? {
        var request = URLRequest(url: URL(string: "http://localhost:11434/api/pull")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60 * 60
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            for try await line in bytes.lines {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if let error = json["error"] as? String { return error }
                if let total = json["total"] as? Double, total > 0, let done = json["completed"] as? Double {
                    helperProgress = done / total
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
