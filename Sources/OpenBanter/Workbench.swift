import AppKit
import Foundation

/// One file or folder in the project tree. Children are read from disk the first time they are needed.
final class FileNode: Identifiable, Hashable {
    /// Left out of the file list. Everything else is shown, hidden (dot) files and folders included.
    static let unlisted: Set<String> = [".DS_Store"]
    /// Bulky folders that file search and the change watcher do not look inside.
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
        let nodes = names.filter { !FileNode.unlisted.contains($0) }.map { name -> FileNode in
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

/// How a file is shown when it is more than plain code.
enum Preview: Equatable {
    case none
    /// A page built by the app (Markdown, notebooks, tables).
    case web(html: String, scripts: Bool)
    /// The file itself is a web page or drawing.
    case page
    case pdf
    /// Anything else macOS knows how to show: pictures, Office files, audio, video.
    case quickLook
}

struct OpenFile: Equatable {
    var path: String
    var text: String
    var language: String
    /// Line to scroll to and mark, counted from 1.
    var line: Int?
    var note: String?
    var preview: Preview = .none

    var hasSource: Bool { !text.isEmpty }
}

struct StackFrame: Identifiable, Hashable {
    let index: Int
    let file: String
    let line: Int
    let function: String
    var id: Int { index }
}

struct Variable: Identifiable, Hashable {
    let name: String
    let type: String
    let value: String
    /// Shape for arrays and tensors, length for lists and the like.
    let detail: String?
    var id: String { name }
}

struct Evaluation: Identifiable, Hashable {
    let id: Int
    let expression: String
    let result: String
    let failed: Bool
}

struct Interpreter: Equatable {
    var path: String
    var label: String
    /// True when it lives in a virtual environment.
    var isEnvironment: Bool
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
        case files = "Files", changes = "Changes", browser = "Browser"
        var id: String { rawValue }
    }

    @Published var tab: Tab = .files
    let browser = BrowserModel()
    @Published var root: String = ""
    @Published var tree: [FileNode] = []
    @Published var filter: String = ""
    @Published var matches: [FileNode] = []
    @Published var openFile: OpenFile?
    /// Folders that are open in the file list.
    @Published var expanded: Set<String> = []

    @Published var changes: [ChangedFile] = []
    @Published var selectedChange: ChangedFile?
    @Published var diff: OpenFile?
    @Published var changesNote: String = ""

    enum RunState { case idle, running, paused }

    @Published var output: String = ""
    @Published var runState: RunState = .idle
    @Published var debugging = false
    @Published var runningFile: String?
    @Published var exitCode: Int32?
    @Published var locations: [CodeLocation] = []
    @Published var showConsole = false
    @Published var showSource = false

    @Published var stack: [StackFrame] = []
    @Published var variables: [Variable] = []
    @Published var selectedFrame = 0
    @Published var pauseNote = ""
    @Published var evaluations: [Evaluation] = []
    /// Lines with a breakpoint, by file.
    @Published var breakpoints: [String: Set<Int>] = [:]
    @Published var interpreter: Interpreter?
    /// Top folder of the project the open file belongs to.
    @Published var projectRoot: String = ""
    @Published var arguments: String = ""

    var running: Bool { runState != .idle }

    var process: Process?
    var commands: FileHandle?
    var session = 0
    private var watcher: FSEventStreamRef?
    private var reloadPending: DispatchWorkItem?
    /// Counts every pause, so a caller can tell a new pause from the one before.
    var pauses = 0
    var lastCommand = ""
    var runFolder = ""
    private var allFiles: [String]?
    static var systemPython: String?

    init() {
        // Writing to a program that has already ended must not take the app down with it.
        signal(SIGPIPE, SIG_IGN)
    }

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
        expanded = []
        filter = ""
        matches = []
        let saved = UserDefaults.standard.dictionary(forKey: "breakpoints:\(directory)") as? [String: [Int]] ?? [:]
        breakpoints = saved.mapValues { Set($0) }
        interpreter = nil
        reloadTree()
        watchFolder()
        Task {
            await refreshChanges()
            await detectInterpreter()
        }
    }

    func reloadTree() {
        tree = root.isEmpty ? [] : (FileNode(path: root, isDirectory: true).children ?? [])
        allFiles = nil
        if !filter.trimmingCharacters(in: .whitespaces).isEmpty { updateFilter() }
    }

    /// Reads the folder again, and the open file and change list with it. Used by the refresh button.
    func refreshEverything() {
        reloadTree()
        if let open = openFile, open.note == nil || open.note == "This file no longer exists." { self.open(open.path, line: open.line) }
        Task { await refreshChanges() }
    }

    // MARK: - Noticing changes on disk

    /// Watches the folder so files added, removed or renamed by anything (OpenCode, a terminal,
    /// another app) show up in the list without pressing refresh.
    private func watchFolder() {
        if let old = watcher {
            FSEventStreamStop(old)
            FSEventStreamInvalidate(old)
            FSEventStreamRelease(old)
            watcher = nil
        }
        guard !root.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info, let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let structural = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagMustScanSubDirs)
            var relevant = false
            for index in 0..<count where flags[index] & structural != 0 {
                // Churn inside build and cache folders is not shown in the list anyway.
                // (One of those folders appearing or going away is still worth showing.)
                let parts = list[index].split(separator: "/").dropLast()
                if !parts.contains(where: { FileNode.skipped.contains(String($0)) }) {
                    relevant = true
                    break
                }
            }
            guard relevant else { return }
            let bench = Unmanaged<Workbench>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in bench.folderChanged() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        watcher = stream
    }

    deinit {
        // The watcher holds a plain pointer to this object, so it must stop before the object goes.
        if let watcher {
            FSEventStreamStop(watcher)
            FSEventStreamInvalidate(watcher)
            FSEventStreamRelease(watcher)
        }
    }

    private func folderChanged() {
        // Several changes in a row (a checkout, an install) become one reload.
        reloadPending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadTree()
            self.browser.filesChanged()
            Task { await self.refreshChanges() }
        }
        reloadPending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    // MARK: - Reading code

    static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns"]
    static let quickLookKinds: Set<String> = pictures.union([
        "docx", "doc", "xlsx", "xls", "pptx", "ppt", "pages", "numbers", "key", "rtf", "rtfd",
        "mp3", "wav", "m4a", "aiff", "flac", "mp4", "mov", "m4v", "avi", "webm",
    ])

    func open(_ path: String, line: Int? = nil) {
        let resolved = Workbench.real(path.hasPrefix("/") ? path : (root as NSString).appendingPathComponent(path))
        let language = URL(fileURLWithPath: resolved).pathExtension.lowercased()
        if resolved != openFile?.path {
            showSource = false
            arguments = UserDefaults.standard.string(forKey: "arguments:\(resolved)") ?? ""
        }
        // A jump to a line only makes sense in the code itself.
        if line != nil { showSource = true }
        tab = .files
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              let size = attributes[.size] as? Int
        else {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil, note: "This file no longer exists.")
            return
        }
        if language == "pdf" {
            openFile = OpenFile(path: resolved, text: "", language: language, preview: .pdf)
            return
        }
        if Workbench.quickLookKinds.contains(language) {
            openFile = OpenFile(path: resolved, text: "", language: language, preview: .quickLook)
            return
        }
        // Notebooks carry their pictures inside the file, so they are allowed to be much bigger.
        let limit = language == "ipynb" ? 300_000_000 : 8_000_000
        if size > limit {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil,
                                note: "This file is \(size / 1_000_000) MB, too large to show here.")
            return
        }
        guard let data = FileManager.default.contents(atPath: resolved) else {
            openFile = OpenFile(path: resolved, text: "", language: "", line: nil, note: "This file could not be read.")
            return
        }
        guard let text = String(data: data, encoding: .utf8) else {
            // Not text: let macOS show whatever it can.
            openFile = OpenFile(path: resolved, text: "", language: language, preview: .quickLook)
            return
        }
        let folder = (resolved as NSString).deletingLastPathComponent
        var preview = Preview.none
        var source = text
        switch language {
        case "md", "markdown", "mdx", "mdown":
            preview = .web(html: Markdown.page(text, folder: folder), scripts: false)
        case "ipynb":
            if let page = Notebook.page(data, folder: folder) { preview = .web(html: page, scripts: true) }
            // The raw file of a big notebook is mostly encoded pictures; not worth showing as text.
            if size > 3_000_000 { source = "" }
        case "csv", "tsv":
            preview = .web(html: Table.page(text, separator: language == "tsv" ? "\t" : ","), scripts: false)
        case "html", "htm", "svg":
            preview = .page
        default:
            break
        }
        openFile = OpenFile(path: resolved, text: source, language: language, line: line, note: nil, preview: preview)
        if Workbench.canDebug(resolved) { Task { await detectInterpreter() } }
    }

    func toggleFolder(_ path: String) {
        if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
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
}
