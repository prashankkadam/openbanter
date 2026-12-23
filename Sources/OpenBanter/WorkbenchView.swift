import SwiftUI

struct WorkbenchView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $bench.tab) {
                ForEach(Workbench.Tab.allCases) { tab in
                    Text(tab == .changes && !bench.changes.isEmpty ? "Changes (\(bench.changes.count))" : tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            switch bench.tab {
            case .files: FilesTab(bench: bench)
            case .changes: ChangesTab(bench: bench)
            case .browser: BrowserTab(browser: bench.browser, folder: bench.root)
            }
        }
        .frame(minWidth: 380, idealWidth: 560)
    }
}

// MARK: - Files

private struct FilesTab: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    TextField("Find a file", text: $bench.filter)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: bench.filter) { _, _ in bench.updateFilter() }
                    Button {
                        bench.refreshEverything()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh the file list")
                }
                .padding(6)
                if bench.filter.trimmingCharacters(in: .whitespaces).isEmpty {
                    List {
                        TreeRows(nodes: bench.tree, bench: bench)
                    }
                    .listStyle(.sidebar)
                } else {
                    List(bench.matches) { node in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(node.name).lineLimit(1)
                            Text(bench.relative(node.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { bench.open(node.path) }
                    }
                    .listStyle(.sidebar)
                }
            }
            .frame(minWidth: 150, idealWidth: 200, maxWidth: 320)

            VSplitView {
                VStack(spacing: 0) {
                    if let file = bench.openFile {
                        FileHeader(bench: bench, file: file)
                        Divider()
                        FileBody(bench: bench, file: file)
                    } else {
                        Placeholder(text: "Pick a file on the left to see it here.")
                    }
                }
                .frame(minWidth: 220, minHeight: 140)
                if bench.showConsole {
                    ConsolePanel(bench: bench)
                        .frame(minHeight: 130, idealHeight: 280)
                }
            }
            .frame(minWidth: 220)
        }
    }
}

/// The bar above an open file: its name, the Play and Debug buttons, and the Python it will run with.
private struct FileHeader: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench
    let file: OpenFile

    var body: some View {
        HStack(spacing: 8) {
            Text(bench.relative(file.path))
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.head)
            if let line = file.line, bench.showSource || file.preview == .none {
                Text("line \(line)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if file.preview != .none, file.hasSource {
                Picker("", selection: $bench.showSource) {
                    Text("Rendered").tag(false)
                    Text("Source").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if Workbench.canRun(file.path) {
                if Workbench.canDebug(file.path) { PythonMenu(bench: bench) }
                if bench.running {
                    Button {
                        bench.stop()
                    } label: {
                        Label("Stop", systemImage: "stop.fill").foregroundStyle(.red)
                    }
                    .help("Stop the running program (Shift-F5)")
                } else {
                    Button {
                        bench.start(file.path, debug: false)
                    } label: {
                        Label("Run", systemImage: "play.fill").foregroundStyle(.green)
                    }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .help("Run this file (Shift-Command-Return)")
                    if Workbench.canDebug(file.path) {
                        Button {
                            bench.start(file.path, debug: true)
                        } label: {
                            Label("Debug", systemImage: "ladybug.fill").foregroundStyle(.orange)
                        }
                        .keyboardShortcut(FunctionKey.f5, modifiers: [])
                        .help("Run this file and pause at your breakpoints. Click a line number to add a breakpoint.")
                    }
                }
            }
            Button("Ask about it") {
                state.draft = "About \(bench.relative(file.path))" + (file.line.map { " (line \($0))" } ?? "") + ": "
            }
            .help("Start a message about this file")
            Button {
                bench.showConsole.toggle()
            } label: {
                Image(systemName: "rectangle.bottomthird.inset.filled")
            }
            .help("Show or hide the output panel")
            Button {
                bench.open(file.path, line: file.line)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Reload from disk")
            Button {
                bench.openInEditor(file.path)
            } label: {
                Image(systemName: "arrow.up.forward.square")
            }
            .help("Open in its usual app")
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

enum FunctionKey {
    static let f5 = KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!))
    static let f6 = KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!))
    static let f7 = KeyEquivalent(Character(UnicodeScalar(NSF7FunctionKey)!))
    static let f8 = KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!))
}

/// Shows which Python will be used, and lets you change it or have OpenCode build an environment.
private struct PythonMenu: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench

    var body: some View {
        Menu {
            if !bench.projectRoot.isEmpty { Text("Project: " + (bench.projectRoot as NSString).abbreviatingWithTildeInPath) }
            if let python = bench.interpreter {
                Text(python.path)
                Text(python.isEnvironment ? "This project's virtual environment" : "No environment for this project yet")
            } else {
                Text("No Python found")
            }
            Divider()
            Button("Ask the assistant to set up this project's environment") {
                Task { await state.send(bench.environmentRequest()) }
            }
            Button("Choose a Python…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.showsHiddenFiles = true
                panel.treatsFilePackagesAsDirectories = true
                panel.directoryURL = URL(fileURLWithPath: bench.projectRoot.isEmpty ? bench.root : bench.projectRoot)
                panel.message = "Pick the python program to run this project with (for example .venv/bin/python)"
                if panel.runModal() == .OK, let url = panel.url { bench.chooseInterpreter(url.path) }
            }
            Button("Look again") { Task { await bench.detectInterpreter() } }
        } label: {
            Label(bench.interpreter?.label ?? "No Python", systemImage: "shippingbox")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("The Python this project runs with")
    }
}

/// The file itself: code, or the rendered page, PDF or picture.
private struct FileBody: View {
    @ObservedObject var bench: Workbench
    let file: OpenFile

    var body: some View {
        if let note = file.note {
            Placeholder(text: note)
        } else if bench.showSource && file.hasSource {
            code
        } else {
            switch file.preview {
            case .none:
                code
            case .web(let html, let scripts):
                WebPreview(content: .built(html: html, scripts: scripts, folder: (file.path as NSString).deletingLastPathComponent),
                           path: file.path) { bench.open($0) }
            case .page:
                WebPreview(content: .file(path: file.path, root: bench.root, text: file.text), path: file.path) { bench.open($0) }
            case .pdf:
                PDFPreview(path: file.path)
            case .quickLook:
                QuickLookPreview(path: file.path)
            }
        }
    }

    private var code: some View {
        CodeView(file: file,
                 breakpoints: bench.breakpoints[file.path] ?? [],
                 executionLine: bench.executionLine(in: file.path),
                 onToggleBreakpoint: Workbench.canDebug(file.path) ? { bench.toggleBreakpoint(file.path, line: $0) } : nil)
    }
}

/// The folders and files at one level of the tree. Clicking a folder's name opens or closes it, same as its arrow.
private struct TreeRows: View {
    let nodes: [FileNode]
    @ObservedObject var bench: Workbench

    var body: some View {
        ForEach(nodes) { node in
            if node.isDirectory {
                DisclosureGroup(isExpanded: Binding(
                    get: { bench.expanded.contains(node.path) },
                    set: { open in
                        if open { bench.expanded.insert(node.path) } else { bench.expanded.remove(node.path) }
                    }
                )) {
                    // Read a folder's contents only once it is opened.
                    if bench.expanded.contains(node.path) {
                        TreeRows(nodes: node.children ?? [], bench: bench)
                    }
                } label: {
                    FileRow(node: node, bench: bench)
                }
            } else {
                FileRow(node: node, bench: bench)
            }
        }
    }
}

private struct FileRow: View {
    let node: FileNode
    @ObservedObject var bench: Workbench

    var body: some View {
        Label(node.name, systemImage: node.isDirectory ? "folder" : "doc.text")
            .lineLimit(1)
            .fontWeight(bench.openFile?.path == node.path ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if node.isDirectory { bench.toggleFolder(node.path) } else { bench.open(node.path) }
            }
    }
}

private struct Placeholder: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
    }
}

// MARK: - Changes

private struct ChangesTab: View {
    @ObservedObject var bench: Workbench

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Not yet committed").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task { await bench.refreshChanges() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("Refresh")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                List(bench.changes) { change in
                    VStack(alignment: .leading, spacing: 1) {
                        Text((change.path as NSString).lastPathComponent).lineLimit(1)
                        Text("\(change.statusWord) · \(change.path)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    .fontWeight(bench.selectedChange == change ? .semibold : .regular)
                    .contentShape(Rectangle())
                    .onTapGesture { Task { await bench.showDiff(change) } }
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 150, idealWidth: 200, maxWidth: 320)

            VStack(spacing: 0) {
                if let diff = bench.diff {
                    HStack {
                        Text(bench.relative(diff.path)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.head)
                        Spacer()
                        Button("Open file") { bench.open(diff.path) }.controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    Divider()
                    CodeView(file: diff, showLineNumbers: false)
                } else {
                    Placeholder(text: bench.changesNote.isEmpty ? "Pick a changed file to see what changed." : bench.changesNote)
                }
            }
            .frame(minWidth: 220)
        }
        .task { await bench.refreshChanges() }
    }
}

// MARK: - Output and debugger

private struct ConsolePanel: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                // The buttons come first so they stay in one place whatever the text beside them says.
                if bench.debugging { controls }
                status
                Spacer()
                TextField("Arguments", text: $bench.arguments)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 150)
                    .disabled(bench.running)
                    .help("Extra words passed to the program, such as --epochs 3")
                Button(bench.exitCode == 0 ? "Ask the assistant about this" : "Ask the assistant to fix it") {
                    if let message = bench.debugRequest() {
                        Task { await state.send(message) }
                    }
                }
                .disabled(bench.output.isEmpty || bench.runState == .running)
                .help("Sends what was run, the result and the output to the conversation")
                Button {
                    bench.showConsole = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Hide this panel")
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if !bench.locations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("Jump to:").font(.caption).foregroundStyle(.secondary)
                        ForEach(bench.locations) { location in
                            Button(location.label) { bench.open(location.path, line: location.line) }
                                .controlSize(.small)
                                .help(bench.relative(location.path))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            }
            Divider()
            HSplitView {
                OutputView(text: bench.output)
                    .frame(minWidth: 160)
                if bench.debugging {
                    DebugSide(bench: bench)
                        .frame(minWidth: 200, idealWidth: 300)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch bench.runState {
        case .running:
            ProgressView().controlSize(.small)
            Text(bench.debugging ? "Debugging \(name)…" : "Running \(name)…").foregroundStyle(.secondary).lineLimit(1)
        case .paused:
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
            Text(bench.pauseNote).lineLimit(1).truncationMode(.middle).help(bench.pauseNote)
        case .idle:
            if let code = bench.exitCode {
                Image(systemName: code == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(code == 0 ? .green : .red)
                Text(code == 0 ? "Finished" : (code == 15 || code == 130 ? "Stopped" : "Failed (exit code \(code))"))
            } else {
                Text(bench.output.isEmpty ? "Nothing has run yet" : "").foregroundStyle(.secondary)
            }
        }
    }

    private var name: String { bench.runningFile.map { ($0 as NSString).lastPathComponent } ?? "" }

    private var controls: some View {
        HStack(spacing: 2) {
            Button { bench.stepOver() } label: { Image(systemName: "arrow.turn.down.right").frame(width: 18) }
                .keyboardShortcut(FunctionKey.f5, modifiers: [])
                .disabled(bench.runState != .paused)
                .help("Next line (F5)")
            Button { bench.stepInto() } label: { Image(systemName: "arrow.down.to.line").frame(width: 18) }
                .keyboardShortcut(FunctionKey.f6, modifiers: [])
                .disabled(bench.runState != .paused)
                .help("Go into the function called on this line (F6)")
            Button { bench.stepOut() } label: { Image(systemName: "arrow.up.to.line").frame(width: 18) }
                .keyboardShortcut(FunctionKey.f7, modifiers: [])
                .disabled(bench.runState != .paused)
                .help("Finish this function and come out of it (F7)")
            Button {
                if bench.runState == .paused { bench.resume() } else { bench.pause() }
            } label: {
                Image(systemName: bench.runState == .paused ? "play.fill" : "pause.fill").frame(width: 18)
            }
            .keyboardShortcut(FunctionKey.f8, modifiers: [])
            .help(bench.runState == .paused ? "Run on, to the next breakpoint or the end (F8)" : "Pause where it is now (F8)")
            Button { bench.stop() } label: { Image(systemName: "stop.fill").foregroundStyle(.red).frame(width: 18) }
                .keyboardShortcut(FunctionKey.f5, modifiers: [.shift])
                .help("Stop (Shift-F5)")
        }
        .buttonStyle(.bordered)
        .fixedSize()
    }
}

/// Variables, the chain of calls that led here, and a box to try an expression.
private struct DebugSide: View {
    @ObservedObject var bench: Workbench
    @State private var expression = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    title("Variables")
                    if bench.runState != .paused {
                        hint("Shown when the program is paused.")
                    } else if bench.variables.isEmpty {
                        hint("None here.")
                    }
                    ForEach(bench.variables) { variable in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(variable.name).font(.system(.callout, design: .monospaced).weight(.semibold))
                                Text([variable.type, variable.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(variable.value)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(4)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                    }
                    if !bench.stack.isEmpty {
                        title("How it got here")
                        ForEach(bench.stack) { frame in
                            HStack(spacing: 6) {
                                Image(systemName: frame.index == bench.selectedFrame ? "arrowtriangle.right.fill" : "circle.fill")
                                    .font(.system(size: frame.index == bench.selectedFrame ? 8 : 4))
                                    .foregroundStyle(frame.index == bench.selectedFrame ? .green : .secondary)
                                    .frame(width: 10)
                                Text(frame.function == "<module>" ? "top of file" : frame.function)
                                    .font(.system(.callout, design: .monospaced))
                                Text("\((frame.file as NSString).lastPathComponent):\(frame.line)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .onTapGesture { bench.selectFrame(frame.index) }
                        }
                    }
                    if !bench.evaluations.isEmpty {
                        title("Tried")
                        ForEach(bench.evaluations.suffix(6)) { item in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.expression).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                Text(item.result)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(item.failed ? .red : .primary)
                                    .lineLimit(6)
                                    .textSelection(.enabled)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            TextField("Try an expression, e.g. batch.shape", text: $expression)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .padding(6)
                .disabled(bench.runState != .paused)
                .onSubmit {
                    bench.evaluate(expression)
                    expression = ""
                }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func title(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 3)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 3)
    }
}

/// Command output: plain monospaced text that stays scrolled to the newest line.
private struct OutputView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.usesFindBar = true
            view.font = Highlighter.font
            view.textContainerInset = NSSize(width: 6, height: 8)
            view.backgroundColor = .textBackgroundColor
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        let atBottom = view.visibleRect.maxY >= view.bounds.maxY - 40
        if text.hasPrefix(view.string), !view.string.isEmpty {
            let added = String(text.dropFirst(view.string.count))
            view.textStorage?.append(NSAttributedString(string: added, attributes: [.font: Highlighter.font, .foregroundColor: NSColor.labelColor]))
        } else {
            view.string = text
            view.font = Highlighter.font
            view.textColor = .labelColor
        }
        if atBottom { view.scrollToEndOfDocument(nil) }
    }
}
