import AppKit
import Foundation

/// Play and Debug: running the open file with the project's Python, and stepping through it.
extension Workbench {
    // MARK: - Which Python

    static func canRun(_ path: String) -> Bool {
        ["py", "sh", "bash", "zsh"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    static func canDebug(_ path: String) -> Bool {
        URL(fileURLWithPath: path).pathExtension.lowercased() == "py"
    }

    /// The project a file belongs to: the git repository it sits in. A conversation is often opened on a
    /// folder that holds many projects, so this is worked out per file, not from the conversation's folder.
    /// Without git, it is the nearest folder above the file that lists dependencies, else the file's own folder.
    static func projectRoot(for path: String) -> String {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser.path
        let start = (path as NSString).deletingLastPathComponent
        var folder = start
        var withDependencies: String?
        while folder.count > 1, folder != home {
            if files.fileExists(atPath: folder + "/.git") { return folder }
            if withDependencies == nil,
               ["pyproject.toml", "requirements.txt", "setup.py", "setup.cfg", "Pipfile", "environment.yml"].contains(where: { files.fileExists(atPath: folder + "/" + $0) }) {
                withDependencies = folder
            }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return withDependencies ?? start
    }

    /// The Python found for a file, looking from the file's folder up to its project's top folder.
    /// In each folder: the one named in `.openbanter.json`, then an environment folder.
    private static func environmentPython(for path: String, project: String) -> String? {
        let files = FileManager.default
        var folder = (path as NSString).deletingLastPathComponent
        while true {
            if let data = files.contents(atPath: folder + "/.openbanter.json"),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               var python = json["python"] as? String, !python.isEmpty {
                python = (python as NSString).expandingTildeInPath
                if !python.hasPrefix("/") { python = (folder as NSString).appendingPathComponent(python) }
                if files.isExecutableFile(atPath: python) { return python }
            }
            for name in [".venv", "venv", "env"] {
                let python = "\(folder)/\(name)/bin/python"
                if files.isExecutableFile(atPath: python) { return python }
            }
            if folder == project || !folder.hasPrefix(project + "/") { return nil }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// Picks the Python for the open file: its project's environment if there is one,
    /// otherwise the Python your terminal uses.
    func detectInterpreter() async {
        guard let path = openFile?.path, Workbench.canDebug(path) else { return }
        let files = FileManager.default
        let project = Workbench.projectRoot(for: path)
        if project != projectRoot { projectRoot = project }
        var chosen = Workbench.environmentPython(for: path, project: project)
        if chosen == nil {
            if Workbench.systemPython == nil {
                // Ask a login shell, so pyenv, conda and the like are respected.
                let found = try? await Tools.run("/bin/zsh", ["-ilc", "command -v python3"])
                let path = found?.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("/") } ?? ""
                Workbench.systemPython = path.hasPrefix("/") ? path : (Tools.find("python3") ?? "")
            }
            if let python = Workbench.systemPython, !python.isEmpty { chosen = python }
        }
        // The open file may have changed while waiting.
        guard openFile?.path == path else { return }
        guard let chosen else {
            interpreter = nil
            return
        }
        let home = (chosen as NSString).deletingLastPathComponent.appending("/..")
        let isEnvironment = files.fileExists(atPath: Workbench.real(home) + "/pyvenv.cfg")
        var label = "System Python"
        if isEnvironment {
            let folder = (Workbench.real(home) as NSString).lastPathComponent
            label = chosen.hasPrefix(project + "/") ? "\((project as NSString).lastPathComponent) \(folder)" : (chosen as NSString).abbreviatingWithTildeInPath
        }
        let result = Interpreter(path: chosen, label: label, isEnvironment: isEnvironment)
        if result != interpreter { interpreter = result }
    }

    /// Remembers a hand-picked Python for the open file's project.
    func chooseInterpreter(_ path: String) {
        guard let file = openFile?.path else { return }
        let project = Workbench.projectRoot(for: file)
        let settings = project + "/.openbanter.json"
        let stored = path.hasPrefix(project + "/") ? String(path.dropFirst(project.count + 1)) : path
        var json: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: settings),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { json = existing }
        json["python"] = stored
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: settings))
        }
        Task { await detectInterpreter() }
    }

    /// The message that asks OpenCode to build the environment for the open file's project.
    func environmentRequest() -> String {
        let file = openFile?.path ?? ""
        let project = Workbench.projectRoot(for: file)
        return """
        I want to run and debug this Python file: \(file)

        It belongs to the project at \(project). Set up a Python virtual environment for that project, in `\(project)/.venv`. \
        Do not create it in the folder this conversation was opened on (\(root)) or anywhere else; that folder can hold many unrelated projects.

        - Use uv if it is installed, otherwise `python3 -m venv`. If the project asks for a specific Python version, use that one.
        - Install all of the project's dependencies, from whichever of these exist in the project: pyproject.toml, a lock file, requirements files, setup.py, environment.yml.
        - Then read the file's imports and those of the project modules it uses, and install anything still missing.
        - Check it worked by importing the file's top-level imports with the new environment's python.
        - If `.venv` already exists there, reuse it and just add what is missing.
        - Do not write any settings file; the app finds `.venv` on its own.

        Finish by telling me in a sentence or two what you installed and anything that failed.
        """
    }

    // MARK: - Breakpoints

    func toggleBreakpoint(_ path: String, line: Int) {
        var lines = breakpoints[path] ?? []
        if lines.contains(line) { lines.remove(line) } else { lines.insert(line) }
        breakpoints[path] = lines.isEmpty ? nil : lines
        UserDefaults.standard.set(breakpoints.mapValues { $0.sorted() }, forKey: "breakpoints:\(root)")
        if debugging { sendBreakpoints() }
    }

    func clearBreakpoints() {
        breakpoints = [:]
        UserDefaults.standard.removeObject(forKey: "breakpoints:\(root)")
        if debugging { sendBreakpoints() }
    }

    private func sendBreakpoints() {
        send(["command": "breakpoints", "files": breakpoints.mapValues { $0.sorted() }])
    }

    /// The line the debugger is showing in this file, if any.
    func executionLine(in path: String) -> Int? {
        guard runState == .paused, stack.indices.contains(selectedFrame), stack[selectedFrame].file == path else { return nil }
        return stack[selectedFrame].line
    }

    // MARK: - Starting and stopping

    func start(_ path: String, debug: Bool) {
        guard runState == .idle, !root.isEmpty else { return }
        UserDefaults.standard.set(arguments, forKey: "arguments:\(path)")
        let kind = URL(fileURLWithPath: path).pathExtension.lowercased()
        let extra = Workbench.splitArguments(arguments)
        // Runs from the top of the file's own project, the way you would in a terminal there.
        let project = Workbench.projectRoot(for: path)

        output = ""
        exitCode = nil
        locations = []
        stack = []
        variables = []
        evaluations = []
        pauseNote = ""
        selectedFrame = 0
        showConsole = true
        session += 1
        let current = session

        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var searchPath = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        environment["PYTHONUNBUFFERED"] = "1"
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"

        var executable = "/bin/zsh"
        var arguments = [path] + extra
        var pipePath: String?
        var pipeDescriptor: Int32 = -1

        if kind == "py" {
            guard let interpreter else {
                output = "No Python was found for this project. Use the Python menu above to choose one, or ask the assistant to set up an environment.\n"
                return
            }
            executable = interpreter.path
            let folder = (interpreter.path as NSString).deletingLastPathComponent
            searchPath.insert(folder, at: 0)
            if interpreter.isEnvironment {
                environment["VIRTUAL_ENV"] = (folder as NSString).deletingLastPathComponent
                environment.removeValue(forKey: "PYTHONHOME")
            }
            if debug {
                do {
                    let helper = try DebugHelper.install()
                    let events = (helper as NSString).deletingLastPathComponent + "/events-\(getpid())-\(current)"
                    unlink(events)
                    guard mkfifo(events, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
                    // Opened for reading and writing so this never waits on the other side.
                    pipeDescriptor = Darwin.open(events, O_RDWR)
                    guard pipeDescriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
                    pipePath = events
                    arguments = ["-u", helper, events, project, path] + extra
                } catch {
                    output = "Could not start the debugger: \(error.localizedDescription)\n"
                    return
                }
            } else {
                arguments = ["-u", path] + extra
            }
        }
        environment["PATH"] = searchPath.joined(separator: ":")
        runFolder = project
        lastCommand = ([kind == "py" ? (interpreter?.label ?? "python") + " python" : "zsh", relative(path)] + extra).joined(separator: " ")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: project)
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let input = Pipe()
        process.standardInput = debug && pipePath != nil ? input : FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
            Task { @MainActor in
                guard let self, self.session == current else { return }
                self.append(chunk)
            }
        }
        let eventDescriptor = pipeDescriptor
        process.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            if eventDescriptor >= 0 {
                // Tell the event reader there is nothing more to come.
                let done = Array("{\"event\":\"closed\"}\n".utf8)
                _ = done.withUnsafeBytes { Darwin.write(eventDescriptor, $0.baseAddress, $0.count) }
            }
            Task { @MainActor in
                guard let self, self.session == current else { return }
                if let chunk = String(data: rest, encoding: .utf8), !chunk.isEmpty { self.append(chunk) }
                self.runState = .idle
                self.debugging = false
                self.runningFile = nil
                self.exitCode = code
                self.process = nil
                self.commands = nil
                self.stack = []
                self.variables = []
                self.pauseNote = ""
                self.findLocations()
                await self.refreshChanges()
            }
        }
        do {
            try process.run()
        } catch {
            output = "Could not start \(executable): \(error.localizedDescription)\n"
            if pipeDescriptor >= 0 { close(pipeDescriptor) }
            if let pipePath { unlink(pipePath) }
            return
        }
        self.process = process
        runState = .running
        runningFile = path
        debugging = pipePath != nil
        if let pipePath {
            commands = input.fileHandleForWriting
            sendBreakpoints()
            readEvents(descriptor: pipeDescriptor, path: pipePath, session: current)
        }
    }

    private func readEvents(descriptor: Int32, path: String, session current: Int) {
        Thread.detachNewThread { [weak self] in
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            reading: while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count <= 0 { break }
                pending.append(buffer, count: count)
                while let newline = pending.firstIndex(of: 10) {
                    let line = pending.subdata(in: pending.startIndex..<newline)
                    pending.removeSubrange(pending.startIndex...newline)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if event["event"] as? String == "closed" { break reading }
                    Task { @MainActor in
                        guard let self, self.session == current else { return }
                        self.handleDebug(event)
                    }
                }
            }
            close(descriptor)
            unlink(path)
        }
    }

    private func send(_ command: [String: Any]) {
        guard let commands, var data = try? JSONSerialization.data(withJSONObject: command) else { return }
        data.append(10)
        try? commands.write(contentsOf: data)
    }

    private func handleDebug(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "stopped":
            let frames = event["stack"] as? [[String: Any]] ?? []
            stack = frames.enumerated().map { index, frame in
                StackFrame(index: index, file: frame["file"] as? String ?? "", line: frame["line"] as? Int ?? 0,
                           function: frame["function"] as? String ?? "")
            }
            variables = Workbench.variables(from: event["locals"])
            selectedFrame = 0
            runState = .paused
            pauses += 1
            let place = stack.first.map { "\(relative($0.file)) line \($0.line)" } ?? ""
            switch event["reason"] as? String {
            case "breakpoint": pauseNote = "Paused at a breakpoint, \(place)"
            case "entry": pauseNote = "Paused on the first line, \(place)"
            case "exception": pauseNote = "Stopped on an error: \(event["message"] as? String ?? "")"
            default: pauseNote = "Paused at \(place)"
            }
            showFrame()
        case "running":
            runState = .running
            pauseNote = ""
        case "locals":
            if event["frame"] as? Int == selectedFrame { variables = Workbench.variables(from: event["locals"]) }
        case "result":
            let failed = event["error"] != nil
            var text = event["error"] as? String ?? event["value"] as? String ?? ""
            if !failed, let shape = event["shape"] as? String { text = "shape \(shape)  " + text }
            evaluations.append(Evaluation(id: evaluations.count, expression: event["expression"] as? String ?? "", result: text, failed: failed))
            // An expression can change things, so read the variables again.
            send(["command": "locals", "frame": selectedFrame])
        default:
            break
        }
    }

    private static func variables(from value: Any?) -> [Variable] {
        (value as? [[String: Any]] ?? []).map { item in
            var detail: String?
            if let shape = item["shape"] { detail = "shape \(shape)" } else if let length = item["length"] { detail = "\(length) items" }
            return Variable(name: item["name"] as? String ?? "", type: item["type"] as? String ?? "",
                            value: item["value"] as? String ?? "", detail: detail)
        }
    }

    /// Brings the code for the selected step of the call stack into view.
    private func showFrame() {
        guard stack.indices.contains(selectedFrame) else { return }
        let frame = stack[selectedFrame]
        showSource = true
        if openFile?.path != frame.file { open(frame.file) }
        if openFile?.line != nil { openFile?.line = nil }
    }

    func selectFrame(_ index: Int) {
        guard runState == .paused, stack.indices.contains(index) else { return }
        selectedFrame = index
        showFrame()
        send(["command": "locals", "frame": index])
    }

    func resume() { step("continue") }
    func stepOver() { step("next") }
    func stepInto() { step("step") }
    func stepOut() { step("out") }

    private func step(_ command: String) {
        guard runState == .paused else { return }
        send(["command": command])
    }

    func pause() {
        guard debugging, runState == .running else { return }
        send(["command": "pause"])
    }

    func evaluate(_ expression: String) {
        let text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard runState == .paused, !text.isEmpty else { return }
        send(["command": "evaluate", "expression": text, "frame": selectedFrame])
    }

    func stop() {
        guard let process, process.isRunning else { return }
        if debugging { send(["command": "stop"]) }
        // Stop the program and anything it started.
        let killer = Process()
        killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        killer.arguments = ["-TERM", "-P", "\(process.processIdentifier)"]
        try? killer.run()
        process.terminate()
    }

    // MARK: - Output

    private func append(_ chunk: String) {
        output += chunk.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Splits "--epochs 3 --name 'my run'" the way a terminal would.
    static func splitArguments(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == " " || character == "\t" {
                if started || !current.isEmpty { result.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
            }
        }
        if started || !current.isEmpty { result.append(current) }
        return result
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
                guard path.hasPrefix(root + "/"), !path.contains("/site-packages/"), !path.contains("/.venv/"),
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
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-runs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("run-\(Int(Date().timeIntervalSince1970)).log")
        try? output.write(to: file, atomically: true, encoding: .utf8)

        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        let tail = lines.suffix(120).joined(separator: "\n")
        let shown = lines.count > 120 ? "the last 120 of \(lines.count) lines" : "all \(lines.count) lines"
        var result = exitCode.map { $0 == 0 ? "It finished without an error code." : "It exited with code \($0)." } ?? "It is still running."
        if runState == .paused, !pauseNote.isEmpty { result = "It is stopped in the debugger. \(pauseNote)." }
        var message = "I ran this in \(runFolder):\n\n```\n\(lastCommand)\n```\n\n\(result) Here is the output (\(shown)); the complete output is saved at \(file.path).\n\n```\n\(tail)\n```\n\n"
        if !locations.isEmpty {
            message += "Places in my code the output points to: " + locations.map { "\(relative($0.path)):\($0.line)" }.joined(separator: ", ") + ".\n\n"
        }
        if runState == .paused, !variables.isEmpty {
            message += "Variables at the stopped line:\n" + variables.map { "- \($0.name) (\($0.type)\($0.detail.map { ", " + $0 } ?? "")) = \($0.value)" }.joined(separator: "\n") + "\n\n"
        }
        message += "Find the cause and fix it. Read the saved output file if you need more than what is shown."
        return message
    }
}
