import AppKit
import Foundation
import Network

/// A small door on this Mac only, through which a coding assistant can operate the debugger
/// and the browser in the code panel. The assistant runs the `ob` command in its shell;
/// `ob` sends the request here. Nothing outside this Mac can reach it.
final class ControlServer {
    /// Where the `ob` command and its connection details live. No spaces in the path, so it is easy to type.
    static var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".openbanter")
    static var command: String { folder.appendingPathComponent("bin/ob").path }

    private var listener: NWListener?
    private let token = UUID().uuidString + UUID().uuidString
    private let queue = DispatchQueue(label: "openbanter.control")
    private let handler: ([String], String) async -> String

    init(handler: @escaping ([String], String) async -> String) {
        self.handler = handler
    }

    /// The `ob` command: a few lines of shell that pass its arguments to the app.
    private static let script = """
    #!/bin/sh
    # Lets a coding assistant operate the debugger and browser in the OpenBanter app.
    # Written by OpenBanter each time it starts. Run `ob help` for the commands.
    DIR="$(cd "$(dirname "$0")/.." && pwd)"
    FILE="$DIR/control.json"
    if [ ! -f "$FILE" ]; then echo "OpenBanter is not running."; exit 1; fi
    PORT=$(/usr/bin/plutil -extract port raw -o - "$FILE")
    TOKEN=$(/usr/bin/plutil -extract token raw -o - "$FILE")
    count=$#
    i=0
    while [ $i -lt $count ]; do
      value=$1
      shift
      set -- "$@" --data-urlencode "a=$value"
      i=$((i + 1))
    done
    exec /usr/bin/curl -s --max-time 330 -H "X-OpenBanter-Token: $TOKEN" --data-urlencode "cwd=$PWD" "$@" "http://127.0.0.1:$PORT/"

    """

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: .any) else {
            Log.write("control: could not open a local port")
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, collected: Data())
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state, let port = listener.port?.rawValue else { return }
            self.publish(port: Int(port))
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        try? FileManager.default.removeItem(at: ControlServer.folder.appendingPathComponent("control.json"))
    }

    /// Writes the command and the connection details, readable by this user only.
    private func publish(port: Int) {
        let files = FileManager.default
        let folder = ControlServer.folder
        try? files.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let details = folder.appendingPathComponent("control.json")
        if let data = try? JSONSerialization.data(withJSONObject: ["port": port, "token": token]) {
            files.createFile(atPath: details.path, contents: data, attributes: [.posixPermissions: 0o600])
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: details.path)
        }
        files.createFile(atPath: ControlServer.command, contents: Data(ControlServer.script.utf8), attributes: [.posixPermissions: 0o755])
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ControlServer.command)
        Log.write("control: ready on a local port")
    }

    private func receive(_ connection: NWConnection, collected: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, finished, error in
            guard let self else { return }
            var all = collected
            if let data { all.append(data) }
            if let request = ControlServer.parse(all) {
                self.answer(connection, request)
            } else if finished || error != nil || all.count > 8 << 20 {
                connection.cancel()
            } else {
                self.receive(connection, collected: all)
            }
        }
    }

    /// Reads one complete request: its headers and the form it carries. Nil until all of it has arrived.
    static func parse(_ data: Data) -> (token: String, arguments: [String], folder: String)? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8)
        else { return nil }
        var length = 0
        var token = ""
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0].lowercased() == "content-length" { length = Int(parts[1]) ?? 0 }
            if parts[0].lowercased() == "x-openbanter-token" { token = parts[1] }
        }
        let body = data[split.upperBound...]
        guard body.count >= length else { return nil }
        var arguments: [String] = []
        var folder = ""
        for pair in (String(data: body.prefix(length), encoding: .utf8) ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let value = String(parts[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            if parts[0] == "a" { arguments.append(value) } else if parts[0] == "cwd" { folder = value }
        }
        return (token, arguments, folder)
    }

    private func answer(_ connection: NWConnection, _ request: (token: String, arguments: [String], folder: String)) {
        guard request.token == token else {
            send(connection, status: "403 Forbidden", "Not allowed.\n")
            return
        }
        Task {
            let reply = await handler(request.arguments, request.folder)
            self.send(connection, status: "200 OK", reply.hasSuffix("\n") ? reply : reply + "\n")
        }
    }

    private func send(_ connection: NWConnection, status: String, _ text: String) {
        let body = Data(text.utf8)
        var message = Data("HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        message.append(body)
        connection.send(content: message, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// What the assistant can ask the app to do, and the quick spoken commands that skip the assistant.
extension AppState {
    static let controlHelp = """
    ob: operate the debugger and browser in the OpenBanter app, so the person can watch.

    Code
      ob open <file>[:line]              Show a file in the code panel.

    Debugger (Python)
      ob debug break <file>:<line>       Add a breakpoint.
      ob debug unbreak <file>:<line>     Remove one.
      ob debug breaks                    List breakpoints.   ob debug clear   Remove them all.
      ob debug start <file> [args...]    Start under the debugger; returns when it pauses or ends.
      ob debug run <file> [args...]      Run without the debugger; returns the output.
      ob debug next | into | out         Step one line / into a call / out of the function.
      ob debug continue                  Run on to the next breakpoint or the end.
      ob debug vars                      Variables at the paused line.
      ob debug stack                     The chain of calls.   ob debug frame <n>   Look at step n of it.
      ob debug eval <expression>         Evaluate (or run a statement) at the paused line.
      ob debug output                    Everything the program has printed.
      ob debug status | stop

    Browser
      ob browser open <address>          A web address, localhost:3000, or a file path. Waits for the page.
      ob browser reload | back | forward | status
      ob browser screenshot              Saves a picture of the page; open the printed file to look at it.
      ob browser text                    The words on the page.
      ob browser elements                Things that can be clicked or typed into.
      ob browser html [selector]         The page's HTML, or one element's.
      ob browser click <target>          A CSS selector, or text=Visible words
      ob browser type <target> <text>    Type into a field.
      ob browser press <key> [target]    For example: Enter
      ob browser wait <target> [seconds] Wait for something to appear.
      ob browser eval <javascript>       Run code in the page; `return` a value to see it.
      ob browser console                 What the page logged, and its errors.

    Relative file paths are taken from the folder you run ob in.
    """

    /// The note that tells an assistant it can operate the panel.
    static var controlNote: String {
        """
        You are working inside the OpenBanter app. Beside this conversation the person sees a code panel with a Python debugger and a built-in web browser, and you can operate both by running `\(ControlServer.command)` in your shell. When they ask you to set a breakpoint, run or debug a file, step through code, check the value or shape of a variable, open or test a web page, or click through a site, do it with that command so they watch it happen, instead of only describing it. Use it too when you want to check your own work on a page or a script. Run `\(ControlServer.command) help` to see every command. Examples: `ob debug break train.py:42`, `ob debug start train.py`, `ob debug next`, `ob debug eval "df.shape"`, `ob browser open localhost:3000`, `ob browser screenshot` (then open the printed file to see the page), `ob browser click "text=Sign in"`, `ob browser console`.
        """
    }

    func startControl() {
        guard control == nil else { return }
        let server = ControlServer { [weak self] arguments, folder in
            await self?.handleControl(arguments, folder: folder) ?? "OpenBanter is closing."
        }
        control = server
        server.start()
    }

    private func absolute(_ path: String, _ folder: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return Workbench.real(expanded) }
        for base in [folder, workbench.root] where !base.isEmpty {
            let candidate = (base as NSString).appendingPathComponent(expanded)
            if FileManager.default.fileExists(atPath: candidate) { return Workbench.real(candidate) }
        }
        return Workbench.real(((folder.isEmpty ? workbench.root : folder) as NSString).appendingPathComponent(expanded))
    }

    /// Splits `file.py:42` into the file and the line.
    private func place(_ text: String, _ folder: String) -> (path: String, line: Int?) {
        if let colon = text.lastIndex(of: ":"), let line = Int(text[text.index(after: colon)...]) {
            return (absolute(String(text[..<colon]), folder), line)
        }
        return (absolute(text, folder), nil)
    }

    func handleControl(_ arguments: [String], folder: String) async -> String {
        guard assistantControl else { return "The person has turned off letting the assistant operate the debugger and browser (Settings → Assistants)." }
        var words = arguments
        guard !words.isEmpty else { return AppState.controlHelp }
        let area = words.removeFirst().lowercased()
        Log.write("control: \(area) \(words.first ?? "")")
        switch area {
        case "help", "-h", "--help":
            return AppState.controlHelp
        case "open":
            guard let target = words.first else { return "Say which file: ob open <file>[:line]" }
            let spot = place(target, folder)
            guard FileManager.default.fileExists(atPath: spot.path) else { return "No such file: \(spot.path)" }
            showPanel(.files)
            workbench.open(spot.path, line: spot.line)
            return "Showing \(workbench.relative(spot.path))" + (spot.line.map { " at line \($0)" } ?? "") + "."
        case "debug":
            return await debugControl(words, folder: folder)
        case "browser":
            return await browserControl(words, folder: folder)
        default:
            return "Unknown command \"\(area)\".\n\n" + AppState.controlHelp
        }
    }

    private func showPanel(_ tab: Workbench.Tab) {
        if !showWorkbench { showWorkbench = true }
        if workbench.tab != tab { workbench.tab = tab }
    }

    // MARK: Debugger

    /// Waits for the program to pause again or to end.
    private func settle(after pausesBefore: Int, seconds: Double = 120) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if workbench.pauses > pausesBefore || !workbench.running { return true }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return false
    }

    private func outputTail(_ limit: Int = 6000) -> String {
        let text = workbench.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "(the program printed nothing)" }
        if text.count <= limit { return text }
        return "(last part of \(text.count) characters; `ob debug output` gives all of it)\n" + String(text.suffix(limit))
    }

    private func variableLines() -> String {
        if workbench.variables.isEmpty { return "  (none)" }
        return workbench.variables.map { variable in
            "  \(variable.name): \(variable.type)" + (variable.detail.map { " [\($0)]" } ?? "") + " = \(variable.value)"
        }.joined(separator: "\n")
    }

    private func stackLines() -> String {
        workbench.stack.map { frame in
            "  \(frame.index == workbench.selectedFrame ? "→" : " ") \(frame.index): \(frame.function) (\(workbench.relative(frame.file)):\(frame.line))"
        }.joined(separator: "\n")
    }

    /// Where things stand, in words an assistant can act on.
    func debugState() -> String {
        switch workbench.runState {
        case .paused:
            var text = workbench.pauseNote.isEmpty ? "Paused." : workbench.pauseNote + "."
            if let frame = workbench.stack.first, let source = try? String(contentsOfFile: frame.file, encoding: .utf8) {
                let lines = source.components(separatedBy: "\n")
                if lines.indices.contains(frame.line - 1) { text += "\nLine \(frame.line): \(lines[frame.line - 1].trimmingCharacters(in: .whitespaces))" }
            }
            return text + "\nVariables:\n" + variableLines() + "\nCalls:\n" + stackLines()
        case .running:
            return "The program is running" + (workbench.debugging ? " under the debugger." : ".") + " Use `ob debug status` to check again, or `ob debug stop`."
        case .idle:
            guard let code = workbench.exitCode else { return "Nothing is running." }
            return "The program ended with exit code \(code).\nOutput:\n" + outputTail()
        }
    }

    private func debugControl(_ arguments: [String], folder: String) async -> String {
        var words = arguments
        guard !words.isEmpty else { return debugState() }
        let action = words.removeFirst().lowercased()
        let bench = workbench
        func step(_ move: () -> Void) async -> String {
            guard bench.runState == .paused else { return "The program is not paused. " + debugState() }
            let before = bench.pauses
            move()
            return await settle(after: before) ? debugState() : "Still running after two minutes. " + debugState()
        }
        switch action {
        case "break", "unbreak":
            guard let target = words.first else { return "Say where: ob debug \(action) <file>:<line>" }
            let spot = place(target, folder)
            guard let line = spot.line else { return "Add the line number, like train.py:42" }
            guard FileManager.default.fileExists(atPath: spot.path) else { return "No such file: \(spot.path)" }
            if action == "break", let problem = AppState.breakpointProblem(path: spot.path, line: line) { return problem }
            let has = bench.breakpoints[spot.path]?.contains(line) ?? false
            if has != (action == "break") { bench.toggleBreakpoint(spot.path, line: line) }
            showPanel(.files)
            bench.open(spot.path, line: line)
            return (action == "break" ? "Breakpoint set at " : "Breakpoint removed from ") + "\(bench.relative(spot.path)):\(line)."
        case "breaks":
            let all = bench.breakpoints.flatMap { file, lines in lines.sorted().map { "  \(bench.relative(file)):\($0)" } }.sorted()
            return all.isEmpty ? "No breakpoints." : "Breakpoints:\n" + all.joined(separator: "\n")
        case "clear":
            bench.clearBreakpoints()
            return "All breakpoints removed."
        case "start", "run":
            guard let target = words.first else { return "Say which file: ob debug \(action) <file> [args...]" }
            let path = place(target, folder).path
            guard FileManager.default.fileExists(atPath: path) else { return "No such file: \(path)" }
            let debug = action == "start"
            guard debug ? Workbench.canDebug(path) : Workbench.canRun(path) else {
                return debug ? "Only Python files can be debugged." : "Only Python files and shell scripts can be run here."
            }
            guard bench.runState == .idle else { return "Something is already running. " + debugState() }
            showPanel(.files)
            bench.open(path)
            await bench.detectInterpreter()
            guard !Workbench.canDebug(path) || bench.interpreter != nil else {
                return "No Python was found for this file's project. Create a virtual environment in \(Workbench.projectRoot(for: path))/.venv and try again."
            }
            bench.arguments = words.dropFirst().map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
            let before = bench.pauses
            bench.start(path, debug: debug)
            guard bench.running || bench.exitCode != nil else { return "The program could not be started." }
            return await settle(after: before) ? debugState() : "Still running after two minutes. " + debugState()
        case "next", "over": return await step { bench.stepOver() }
        case "into", "in": return await step { bench.stepInto() }
        case "out": return await step { bench.stepOut() }
        case "continue", "resume": return await step { bench.resume() }
        case "vars", "variables":
            guard bench.runState == .paused else { return "The program is not paused. " + debugState() }
            return "Variables:\n" + variableLines()
        case "stack":
            guard bench.runState == .paused else { return "The program is not paused. " + debugState() }
            return "Calls:\n" + stackLines()
        case "frame":
            guard bench.runState == .paused, let index = words.first.flatMap(Int.init), bench.stack.indices.contains(index) else {
                return "Give a step number from `ob debug stack`, while paused."
            }
            bench.selectFrame(index)
            try? await Task.sleep(nanoseconds: 400_000_000)
            return "Looking at step \(index).\nVariables:\n" + variableLines()
        case "eval":
            guard bench.runState == .paused else { return "The program is not paused. " + debugState() }
            let expression = words.joined(separator: " ")
            guard !expression.isEmpty else { return "Say what to evaluate: ob debug eval <expression>" }
            let before = bench.evaluations.count
            bench.evaluate(expression)
            let deadline = Date().addingTimeInterval(30)
            while bench.evaluations.count == before, Date() < deadline { try? await Task.sleep(nanoseconds: 60_000_000) }
            guard let result = bench.evaluations.last, bench.evaluations.count > before else { return "No answer within 30 seconds." }
            return (result.failed ? "Error: " : "") + (result.result.isEmpty ? "(done, no value)" : result.result)
        case "output":
            let text = bench.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "(the program printed nothing)" : text
        case "status":
            return debugState()
        case "stop":
            guard bench.running else { return "Nothing is running." }
            bench.stop()
            let deadline = Date().addingTimeInterval(10)
            while bench.running, Date() < deadline { try? await Task.sleep(nanoseconds: 80_000_000) }
            return bench.running ? "Asked it to stop; it has not ended yet." : "Stopped."
        default:
            return "Unknown debugger command \"\(action)\". Run `ob help`."
        }
    }

    /// Why a breakpoint on this line would never be reached, or nil if the line looks fine.
    nonisolated static func breakpointProblem(path: String, line: Int) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let name = (path as NSString).lastPathComponent
        guard line >= 1, line <= lines.count else { return "No breakpoint set: \(name) has only \(lines.count) lines." }
        func isCode(_ index: Int) -> Bool {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }
        if isCode(line - 1) { return nil }
        let kind = lines[line - 1].trimmingCharacters(in: .whitespaces).isEmpty ? "an empty line" : "a comment"
        let next = (line..<lines.count).first(where: isCode).map { " The next line with code is \($0 + 1)." } ?? ""
        return "No breakpoint set: line \(line) of \(name) is \(kind), so the program would never stop there.\(next)"
    }

    // MARK: Browser

    private func pageStatus() async -> String {
        let browser = workbench.browser
        guard !browser.isBlank else { return "No page is open. Use: ob browser open <address>" }
        // A page that failed to load has no name or address of its own; whatever is still showing is the page before it.
        if let problem = browser.lastProblem { return "Could not load \(browser.address): \(problem)" }
        // Ask the page itself; the title WebKit reports can lag behind.
        let asked = await browser.run("return document.title;")
        let title = asked.failed || asked.value.isEmpty ? (browser.webView.title ?? "") : asked.value
        if !title.isEmpty, browser.title != title { browser.title = title }
        var text = "Page: \(title.isEmpty ? "(no title)" : title)\nAddress: \(browser.webView.url?.absoluteString ?? browser.address)"
        let errors = browser.console.filter { $0.hasPrefix("[error]") }
        if !errors.isEmpty { text += "\nErrors on the page (\(errors.count)):\n" + errors.suffix(10).map { "  " + $0 }.joined(separator: "\n") }
        return text
    }

    private func browserControl(_ arguments: [String], folder: String) async -> String {
        var words = arguments
        let browser = workbench.browser
        guard !words.isEmpty else { return await pageStatus() }
        let action = words.removeFirst().lowercased()
        showPanel(.browser)
        if action != "open", action != "status", browser.isBlank { return "No page is open. Use: ob browser open <address>" }
        /// Lets the page react to a click or a keystroke, including starting to load another page.
        func afterAction() async {
            try? await Task.sleep(nanoseconds: 350_000_000)
            await browser.waitForLoad()
        }
        switch action {
        case "open", "go":
            guard let address = words.first else { return "Say where: ob browser open <address>" }
            guard browser.go(address, relativeTo: folder.isEmpty ? workbench.root : folder) else { return "That does not look like an address or a file: \(address)" }
            await browser.waitForLoad()
            return await pageStatus()
        case "reload":
            browser.reload()
            await browser.waitForLoad()
            return await pageStatus()
        case "back", "forward":
            guard action == "back" ? browser.webView.canGoBack : browser.webView.canGoForward else { return "There is no page to go \(action) to." }
            if action == "back" { browser.webView.goBack() } else { browser.webView.goForward() }
            await afterAction()
            return await pageStatus()
        case "status":
            return await pageStatus()
        case "screenshot":
            guard let file = await browser.snapshot() else { return "The picture could not be taken." }
            return "Saved a picture of the page. Open this file to look at it:\n\(file.path)"
        case "text":
            let result = await browser.run("return document.body ? document.body.innerText : '';")
            let text = result.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.failed ? "Error: \(result.value)" : (text.isEmpty ? "(the page shows no words)" : text)
        case "html":
            let result = words.isEmpty
                ? await browser.run("return document.documentElement.outerHTML;")
                : await browser.run("var e = obFind(target); return e ? e.outerHTML : null;", ["target": words.joined(separator: " ")])
            if result.failed { return "Error: \(result.value)" }
            return result.value.isEmpty ? "Nothing matches that." : result.value
        case "elements":
            let result = await browser.run("""
            var out = [];
            Array.prototype.forEach.call(document.querySelectorAll("a,button,input,select,textarea,[role=button],[role=link],[role=tab],summary"), function (e) {
              var box = e.getBoundingClientRect();
              if (box.width === 0 && box.height === 0) return;
              var hint = e.id ? "#" + e.id : (e.name ? e.tagName.toLowerCase() + "[name=\\"" + e.name + "\\"]" : "");
              out.push(obName(e) + (e.type ? " type=" + e.type : "") + (hint ? "   selector: " + hint : ""));
            });
            return out.join("\\n");
            """)
            if result.failed { return "Error: \(result.value)" }
            return result.value.isEmpty ? "Nothing on the page can be clicked or typed into." : result.value
        case "click":
            guard !words.isEmpty else { return "Say what to click: a CSS selector, or text=Visible words" }
            let result = await browser.run("""
            var e = obFind(target);
            if (!e) return null;
            e.scrollIntoView({ block: "center" });
            var name = obName(e);
            e.click();
            return name;
            """, ["target": words.joined(separator: " ")])
            if result.failed { return "Error: \(result.value)" }
            guard !result.value.isEmpty else { return "Nothing matches \"\(words.joined(separator: " "))\". Try `ob browser elements`." }
            await afterAction()
            return "Clicked \(result.value).\n" + (await pageStatus())
        case "type":
            guard words.count >= 2 else { return "Use: ob browser type <target> <text>" }
            let result = await browser.run("""
            var e = obFind(target);
            if (!e) return null;
            e.scrollIntoView({ block: "center" });
            e.focus();
            if (e.isContentEditable) {
              e.textContent = text;
            } else {
              var proto = e.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : (e.tagName === "SELECT" ? HTMLSelectElement.prototype : HTMLInputElement.prototype);
              var setter = Object.getOwnPropertyDescriptor(proto, "value");
              if (setter && setter.set) setter.set.call(e, text); else e.value = text;
            }
            e.dispatchEvent(new Event("input", { bubbles: true }));
            e.dispatchEvent(new Event("change", { bubbles: true }));
            return obName(e);
            """, ["target": words[0], "text": words.dropFirst().joined(separator: " ")])
            if result.failed { return "Error: \(result.value)" }
            return result.value.isEmpty ? "Nothing matches \"\(words[0])\". Try `ob browser elements`." : "Typed into \(result.value)."
        case "press":
            guard let key = words.first else { return "Use: ob browser press <key> [target]" }
            let result = await browser.run("""
            var e = target ? obFind(target) : (document.activeElement || document.body);
            if (!e) return null;
            if (target) e.focus();
            var options = { key: key, code: key, bubbles: true, cancelable: true };
            var carryOn = e.dispatchEvent(new KeyboardEvent("keydown", options));
            e.dispatchEvent(new KeyboardEvent("keypress", options));
            e.dispatchEvent(new KeyboardEvent("keyup", options));
            if (carryOn && key === "Enter" && e.form) { if (e.form.requestSubmit) e.form.requestSubmit(); else e.form.submit(); }
            return obName(e);
            """, ["key": key, "target": words.count > 1 ? words.dropFirst().joined(separator: " ") : ""])
            if result.failed { return "Error: \(result.value)" }
            guard !result.value.isEmpty else { return "Nothing matches that. Try `ob browser elements`." }
            await afterAction()
            return "Pressed \(key) on \(result.value).\n" + (await pageStatus())
        case "wait":
            guard let target = words.first else { return "Use: ob browser wait <target> [seconds]" }
            let seconds = min(words.count > 1 ? Double(words[1]) ?? 10 : 10, 120)
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                let found = await browser.run("var e = obFind(target); return e ? obName(e) : null;", ["target": target])
                if !found.failed, !found.value.isEmpty { return "It is there: \(found.value)." }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return "\"\(target)\" did not appear within \(Int(seconds)) seconds."
        case "eval":
            let code = words.joined(separator: " ")
            guard !code.isEmpty else { return "Use: ob browser eval <javascript>" }
            var result = await browser.run(code)
            // A bare expression has no `return`; give its value anyway.
            if !result.failed, result.value.isEmpty, !code.contains("return") {
                let wrapped = await browser.run("return (\(code));")
                if !wrapped.failed { result = wrapped }
            }
            return (result.failed ? "Error: " : "") + (result.value.isEmpty ? "(done, no value)" : result.value)
        case "console":
            return browser.console.isEmpty ? "The page has written nothing to its console." : browser.console.joined(separator: "\n")
        default:
            return "Unknown browser command \"\(action)\". Run `ob help`."
        }
    }

    // MARK: Quick spoken commands

    /// Short commands that act at once, without going to the assistant. `simple` is what was heard,
    /// in lower case with punctuation removed. Returns what to say back, or nil if it is not one of them.
    func quickCommand(_ simple: String) async -> String? {
        let bench = workbench
        let said = simple.replacingOccurrences(of: "^(please |okay |ok |now |and |then )+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "( please| now)+$", with: "", options: .regularExpression)
        func moved(_ move: () -> Void) async -> String {
            let before = bench.pauses
            move()
            guard await settle(after: before, seconds: 20) else { return "Still running." }
            return spokenState()
        }
        if bench.runState == .paused {
            if ["next", "next line", "step", "step over", "go to the next line", "next one", "one more"].contains(said) { return await moved { bench.stepOver() } }
            if ["step in", "step into", "step into it", "go in", "go into it", "step into the function", "go into the function"].contains(said) { return await moved { bench.stepInto() } }
            if ["step out", "step out of it", "come out", "go out", "finish this function", "step out of the function"].contains(said) { return await moved { bench.stepOut() } }
            if ["continue", "resume", "keep going", "run on", "go on", "carry on", "run to the end", "continue running"].contains(said) { return await moved { bench.resume() } }
        }
        if bench.running, ["stop debugging", "stop the program", "stop the debugger", "stop the run", "kill it", "kill the program"].contains(said) {
            bench.stop()
            return "Stopped."
        }
        if let file = bench.openFile?.path {
            let pattern = "^(?:(put|set|add|place|remove|delete|clear|take off) )?(?:a |the )?break ?point (?:on|at|from) line (\\d+)$"
            if let regex = try? NSRegularExpression(pattern: pattern),
               let found = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)),
               let lineRange = Range(found.range(at: 2), in: said), let line = Int(said[lineRange]) {
                let verb = Range(found.range(at: 1), in: said).map { String(said[$0]) } ?? ""
                let removing = ["remove", "delete", "clear", "take off"].contains(verb)
                if !removing, let problem = AppState.breakpointProblem(path: file, line: line) { return problem }
                let has = bench.breakpoints[file]?.contains(line) ?? false
                if has == removing { bench.toggleBreakpoint(file, line: line) }
                showPanel(.files)
                bench.open(file, line: line)
                return removing ? "Breakpoint removed from line \(line)." : "Breakpoint on line \(line)."
            }
            if bench.runState == .idle {
                let debug = ["debug it", "debug this", "debug this file", "debug the file", "start debugging", "start the debugger", "run the debugger"].contains(said)
                let run = ["run it", "run this", "run this file", "run the file", "run the program", "run the script"].contains(said)
                if debug || run {
                    guard debug ? Workbench.canDebug(file) : Workbench.canRun(file) else { return "This kind of file cannot be \(debug ? "debugged" : "run") here." }
                    showPanel(.files)
                    await bench.detectInterpreter()
                    let before = bench.pauses
                    bench.start(file, debug: debug)
                    guard await settle(after: before, seconds: 30) else { return "It is running." }
                    return spokenState()
                }
            }
        }
        return nil
    }

    /// The debugger's state, short enough to say aloud.
    private func spokenState() -> String {
        let bench = workbench
        switch bench.runState {
        case .paused:
            guard let frame = bench.stack.first else { return "Paused." }
            if bench.pauseNote.hasPrefix("Stopped on an error") { return "It stopped on an error at line \(frame.line)." }
            return "Line \(frame.line)" + (frame.function == "<module>" ? "." : ", in \(frame.function).")
        case .running:
            return "Still running."
        case .idle:
            guard let code = bench.exitCode else { return "Done." }
            return code == 0 ? "The program finished." : "The program ended with an error."
        }
    }
}
