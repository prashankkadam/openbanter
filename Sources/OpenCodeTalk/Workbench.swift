import AppKit
import Foundation

/// One file or folder in the project tree. Children are read from disk the first time they are needed.
final class FileNode: Identifiable, Hashable {
    static let skipped: Set<String> = [".git", "node_modules", ".build", "build", "__pycache__", ".venv", "venv",
                                       ".mypy_cache", ".pytest_cache", ".ruff_cache", ".DS_Store", ".idea", "dist", ".swiftpm"]

    let path: String
    let name: String
    let isDirectory: Bool
    var id: String { path }

    init(path: String, isDirectory: Bool) {
        self.path = path
        self.name = URL(fileURLWithPath: path).lastPathComponent
        self.isDirectory = isDirectory
    }

    private var loaded: [FileNode]?

    var children: [FileNode]? {
        guard isDirectory else { return nil }
        if let loaded { return loaded }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        let nodes = names.filter { !FileNode.skipped.contains($0) }.map { name -> FileNode in
            let child = (path as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: child, isDirectory: &isDir)
            return FileNode(path: child, isDirectory: isDir.boolValue)
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        loaded = nodes
        return nodes
    }

    static func == (a: FileNode, b: FileNode) -> Bool { a.path == b.path }
    func hash(into hasher: inout Hasher) { hasher.combine(path) }
}

struct OpenFile: Equatable {
    var path: String
    var text: String
    var language: String
    /// Line to scroll to and mark, counted from 1.
    var line: Int?
    var note: String?
}

struct ChangedFile: Identifiable, Hashable {
    let status: String
    let path: String
    var id: String { path }

    var statusWord: String {
        if status.contains("?") { return "new" }
        if status.contains("D") { return "deleted" }
        if status.contains("A") { return "added" }
        if status.contains("R") { return "renamed" }
        return "changed"
    }
}

struct CodeLocation: Identifiable, Hashable {
    let path: String
    let line: Int
    var id: String { "\(path):\(line)" }
    var label: String { "\(URL(fileURLWithPath: path).lastPathComponent):\(line)" }
}

/// The side panel beside a conversation: browse and read the project's code, see what
/// changed, and run commands with their output captured.
@MainActor
final class Workbench: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case files = "Files", changes = "Changes", run = "Run"
        var id: String { rawValue }
    }

    @Published var tab: Tab = .files
    @Published var root: String = ""
    @Published var tree: [FileNode] = []
    @Published var filter: String = ""
    @Published var matches: [FileNode] = []
    @Published var openFile: OpenFile?

    @Published var changes: [ChangedFile] = []
    @Published var selectedChange: ChangedFile?
    @Published var diff: OpenFile?
    @Published var changesNote: String = ""

    @Published var command: String = ""
    @Published var output: String = ""
    @Published var running = false
    @Published var exitCode: Int32?
    @Published var locations: [CodeLocation] = []
    @Published var history: [String] = []

    private var process: Process?
    private var allFiles: [String]?

    /// The one true spelling of a path, so "/tmp/x" and "/private/tmp/x" compare as equal.
    static func real(_ path: String) -> String {
        guard !path.isEmpty, let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func setRoot(_ folder: String) {
        let directory = Workbench.real(folder)
        guard directory != root else { return }
        root = directory
        openFile = nil
        diff = nil
        selectedChange = nil
        allFiles = nil
        filter = ""
        matches = []
        history = UserDefaults.standard.stringArray(forKey: "run-history:\(directory)") ?? []
        command = history.first ?? ""
        reloadTree()
        Task { await refreshChanges() }
    }

    func reloadTree() {
        tree = root.isEmpty ? [] : (FileNode(path: root, isDirectory: true).children ?? [])
        allFiles = nil
    }

    // MARK: - Reading code

    func open(_ path: String, line: Int? = nil) {
        let resolved = Workbench.real(path.hasPrefix("/") ? path : (root as NSString).appendingPathComponent(path))
        let language = URL(fileURLWithPath: resolved).pathExtension.lowercased()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              let size = attributes[.size] as? Int
        else {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil, note: "This file no longer exists.")
            return
        }
        if size > 8_000_000 {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil,
                                note: "This file is \(size / 1_000_000) MB, too large to show here.")
            return
        }
        guard let data = FileManager.default.contents(atPath: resolved),
              let text = String(data: data, encoding: .utf8)
        else {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil, note: "Not a text file.")
            return
        }
        openFile = OpenFile(path: resolved, text: text, language: language, line: line, note: nil)
        tab = .files
    }

    func relative(_ path: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

    func openInEditor(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Finds files by name anywhere in the project.
    func updateFilter() {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else {
            matches = []
            return
        }
        if allFiles == nil { allFiles = Workbench.listFiles(under: root) }
        let found = (allFiles ?? []).filter { $0.lowercased().contains(query) }
        matches = found.sorted { a, b in
            let an = (a as NSString).lastPathComponent.lowercased().contains(query)
            let bn = (b as NSString).lastPathComponent.lowercased().contains(query)
            if an != bn { return an }
            return a.count < b.count
        }.prefix(200).map { FileNode(path: (root as NSString).appendingPathComponent($0), isDirectory: false) }
    }

    private static func listFiles(under root: String) -> [String] {
        var result: [String] = []
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        while let item = walker.nextObject() as? String {
            let name = (item as NSString).lastPathComponent
            if FileNode.skipped.contains(name) {
                walker.skipDescendants()
                continue
            }
            if walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
                result.append(item)
                if result.count >= 60_000 { break }
            }
        }
        return result
    }

    // MARK: - What changed

    func refreshChanges() async {
        guard !root.isEmpty, let git = Tools.find("git") else { return }
        guard let status = try? await Tools.run(git, ["-C", root, "status", "--porcelain", "--untracked-files=all"]),
              status.status == 0
        else {
            changes = []
            changesNote = "This folder is not tracked by git, so changes can't be listed."
            return
        }
        changes = status.output.split(separator: "\n").compactMap { line in
            guard line.count > 3 else { return nil }
            var path = String(line.dropFirst(3))
            if let arrow = path.range(of: " -> ") { path = String(path[arrow.upperBound...]) }
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return ChangedFile(status: String(line.prefix(2)), path: path)
        }
        changesNote = changes.isEmpty ? "No uncommitted changes." : ""
        if let selected = selectedChange, changes.contains(selected) {
            await showDiff(selected)
        } else {
            selectedChange = nil
            diff = nil
        }
    }

    func showDiff(_ change: ChangedFile) async {
        selectedChange = change
        guard let git = Tools.find("git") else { return }
        let full = (root as NSString).appendingPathComponent(change.path)
        if change.status.contains("?") {
            let text = (FileManager.default.contents(atPath: full).flatMap { String(data: $0, encoding: .utf8) }) ?? ""
            let added = text.split(separator: "\n", omittingEmptySubsequences: false).map { "+\($0)" }.joined(separator: "\n")
            diff = OpenFile(path: full, text: "New file\n\n" + added, language: "diff", line: nil, note: nil)
            return
        }
        let result = try? await Tools.run(git, ["-C", root, "diff", "HEAD", "--", change.path])
        diff = OpenFile(path: full, text: result?.output ?? "", language: "diff", line: nil, note: nil)
    }

    // MARK: - Running things

    func run() {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running, !root.isEmpty else { return }
        history.removeAll { $0 == text }
        history.insert(text, at: 0)
        history = Array(history.prefix(20))
        UserDefaults.standard.set(history, forKey: "run-history:\(root)")

        output = ""
        exitCode = nil
        locations = []
        running = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A login shell, so pyenv, conda and the rest of the usual terminal setup apply.
        process.arguments = ["-lc", text]
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
            Task { @MainActor in self?.append(chunk) }
        }
        process.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in
                guard let self else { return }
                if let chunk = String(data: rest, encoding: .utf8), !chunk.isEmpty { self.append(chunk) }
                self.running = false
                self.exitCode = code
                self.process = nil
                self.findLocations()
                await self.refreshChanges()
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            running = false
            output = "Could not start: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard let process, process.isRunning else { return }
        // Stop the command and anything it started.
        let pid = process.processIdentifier
        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        killer.arguments = ["-TERM", "-P", "\(pid)"]
        try? killer.run()
        process.terminate()
    }

    private func append(_ chunk: String) {
        output += Workbench.stripControlCodes(chunk)
    }

    private static func stripControlCodes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Pulls "file and line" mentions out of the output (Python tracebacks, compiler errors, test failures).
    private func findLocations() {
        var found: [CodeLocation] = []
        let patterns = [
            "File \"([^\"]+)\", line (\\d+)",
            "(?m)(?:^|[\\s(\\[])((?:[\\w.@~+-]*/)*[\\w.@+-]+\\.[A-Za-z]{1,6}):(\\d+)",
        ]
        let text = output as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: output, range: NSRange(location: 0, length: text.length)) {
                let raw = text.substring(with: match.range(at: 1))
                guard let line = Int(text.substring(with: match.range(at: 2))) else { continue }
                let path = Workbench.real(raw.hasPrefix("/") ? raw : (root as NSString).appendingPathComponent(raw))
                // Only code inside this project; library internals are rarely where the fix goes.
                guard path.hasPrefix(root + "/"), !path.contains("/site-packages/"),
                      FileManager.default.fileExists(atPath: path)
                else { continue }
                let location = CodeLocation(path: path, line: line)
                found.removeAll { $0 == location }
                found.append(location)
            }
        }
        // The last mentions are closest to the error.
        locations = Array(found.suffix(8).reversed())
    }

    /// Saves the whole output to a file and builds a message asking OpenCode to look into it.
    /// The message carries the end of the output and points at the file for the rest, so nothing is lost.
    func debugRequest() -> String? {
        guard !output.isEmpty else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-talk-runs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("run-\(Int(Date().timeIntervalSince1970)).log")
        try? output.write(to: file, atomically: true, encoding: .utf8)

        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        let tail = lines.suffix(120).joined(separator: "\n")
        let shown = lines.count > 120 ? "the last 120 of \(lines.count) lines" : "all \(lines.count) lines"
        let result = exitCode.map { $0 == 0 ? "It finished without an error code." : "It exited with code \($0)." } ?? "It is still running."
        var message = "I ran this in \(root):\n\n```\n\(command)\n```\n\n\(result) Here is the output (\(shown)); the complete output is saved at \(file.path).\n\n```\n\(tail)\n```\n\n"
        if !locations.isEmpty {
            message += "Places in my code the output points to: " + locations.map { "\(relative($0.path)):\($0.line)" }.joined(separator: ", ") + ".\n\n"
        }
        message += "Find the cause and fix it. Read the saved output file if you need more than what is shown."
        return message
    }
}
