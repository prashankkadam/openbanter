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
            case .run: RunTab(bench: bench)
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
                TextField("Find a file", text: $bench.filter)
                    .textFieldStyle(.roundedBorder)
                    .padding(6)
                    .onChange(of: bench.filter) { _, _ in bench.updateFilter() }
                if bench.filter.trimmingCharacters(in: .whitespaces).isEmpty {
                    List(bench.tree, children: \.children) { node in
                        FileRow(node: node, bench: bench)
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

            VStack(spacing: 0) {
                if let file = bench.openFile {
                    HStack(spacing: 8) {
                        Text(bench.relative(file.path))
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.head)
                        if let line = file.line {
                            Text("line \(line)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ask about it") {
                            state.draft = "About \(bench.relative(file.path))" + (file.line.map { " (line \($0))" } ?? "") + ": "
                        }
                        .help("Start a message about this file")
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
                        .help("Open in your editor")
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    Divider()
                    if let note = file.note {
                        Placeholder(text: note)
                    } else {
                        CodeView(file: file)
                    }
                } else {
                    Placeholder(text: "Pick a file on the left to read it here.")
                }
            }
            .frame(minWidth: 220)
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
            .contentShape(Rectangle())
            .onTapGesture {
                if !node.isDirectory { bench.open(node.path) }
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

// MARK: - Run

private struct RunTab: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var bench: Workbench

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Command to run, e.g. python train.py or pytest -x", text: $bench.command)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit { bench.run() }
                if !bench.history.isEmpty {
                    Menu {
                        ForEach(bench.history, id: \.self) { item in
                            Button(item) { bench.command = item }
                        }
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Earlier commands in this project")
                }
                if bench.running {
                    Button("Stop", role: .destructive) { bench.stop() }
                } else {
                    Button("Run") { bench.run() }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .disabled(bench.command.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(8)

            HStack(spacing: 8) {
                if bench.running {
                    ProgressView().controlSize(.small)
                    Text("Running in \(URL(fileURLWithPath: bench.root).lastPathComponent)…").foregroundStyle(.secondary)
                } else if let code = bench.exitCode {
                    Image(systemName: code == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(code == 0 ? .green : .red)
                    Text(code == 0 ? "Finished" : "Failed (exit code \(code))")
                } else {
                    Text("Runs in \(bench.root)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer()
                Button(bench.exitCode == 0 || bench.exitCode == nil ? "Ask OpenCode about this" : "Ask OpenCode to fix it") {
                    if let message = bench.debugRequest() {
                        Task { await state.send(message) }
                    }
                }
                .disabled(bench.output.isEmpty || bench.running)
                .help("Sends the command, its result and the output to the conversation")
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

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
            OutputView(text: bench.output)
        }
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
