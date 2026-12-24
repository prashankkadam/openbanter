import SwiftUI

/// The assistant's question, with its choices. Answers go back to the assistant, which then carries on.
struct QuestionSheet: View {
    @EnvironmentObject var state: AppState
    let ask: QuestionAsk
    @State private var picked: [String: Set<String>] = [:]
    @State private var typed: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ask.title).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ask.questions) { question in
                        VStack(alignment: .leading, spacing: 8) {
                            if !question.header.isEmpty {
                                Text(question.header.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            Text(question.text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            if question.multiple { Text("Pick any that apply.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(question.choices) { choice in
                                Button {
                                    toggle(choice, in: question)
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Image(systemName: isPicked(choice, in: question)
                                              ? (question.multiple ? "checkmark.square.fill" : "largecircle.fill.circle")
                                              : (question.multiple ? "square" : "circle"))
                                            .foregroundStyle(isPicked(choice, in: question) ? Color.accentColor : Color.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(choice.label)
                                            if !choice.detail.isEmpty {
                                                Text(choice.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(isPicked(choice, in: question) ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07),
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if question.allowsOther {
                                TextField(question.choices.isEmpty ? "Your answer" : "Or something else", text: Binding(
                                    get: { typed[question.key] ?? "" },
                                    set: { typed[question.key] = $0 }))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 440)
            HStack {
                Button("Skip") { state.answerQuestion(nil) }
                    .help("Send no answer. The assistant carries on with its own judgment.")
                Spacer()
                Button("Send Answer") { state.answerQuestion(QuestionSheet.answers(for: ask, picked: picked, typed: typed)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!QuestionSheet.complete(ask, picked: picked, typed: typed))
            }
        }
        .padding(20)
        .frame(width: 540)
        .interactiveDismissDisabled()
    }

    private func isPicked(_ choice: AskedQuestion.Choice, in question: AskedQuestion) -> Bool {
        picked[question.key]?.contains(choice.value) ?? false
    }

    private func toggle(_ choice: AskedQuestion.Choice, in question: AskedQuestion) {
        var set = picked[question.key] ?? []
        if question.multiple {
            if set.contains(choice.value) { set.remove(choice.value) } else { set.insert(choice.value) }
        } else {
            set = set.contains(choice.value) ? [] : [choice.value]
            if !set.isEmpty { typed[question.key] = "" }
        }
        picked[question.key] = set
    }

    /// The answers in the order the choices were offered, with anything typed added (or used instead, for a single pick).
    static func answers(for ask: QuestionAsk, picked: [String: Set<String>], typed: [String: String]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for question in ask.questions {
            var list = question.choices.map(\.value).filter { picked[question.key]?.contains($0) ?? false }
            let own = (typed[question.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { if question.multiple { list.append(own) } else { list = [own] } }
            out[question.key] = list
        }
        return out
    }

    static func complete(_ ask: QuestionAsk, picked: [String: Set<String>], typed: [String: String]) -> Bool {
        answers(for: ask, picked: picked, typed: typed).allSatisfy { !$0.value.isEmpty }
    }
}

/// The assistant's own to-do list for the job in hand.
struct TodoStrip: View {
    let todos: [TodoItem]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                open.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                    Image(systemName: "checklist").foregroundStyle(.secondary)
                    Text(TodoItem.summary(todos)).font(.callout.weight(.medium)).lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .help("The assistant's own to-do list for this job.")
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(todos) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: item.state == .done ? "checkmark.circle.fill" : (item.state == .doing ? "circle.dotted.circle" : "circle"))
                                    .foregroundStyle(item.state == .done ? Color.green : (item.state == .doing ? Color.accentColor : Color.secondary))
                                Text(item.text).font(.callout)
                                    .strikethrough(item.state == .done)
                                    .foregroundStyle(item.state == .done ? .secondary : .primary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 34)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 150)
            }
        }
        .background(Color.secondary.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// A line about something the app just did.
struct NoticeBar: View {
    @EnvironmentObject var state: AppState
    let words: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
            Text(words).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                state.notice = nil
            } label: {
                Image(systemName: "xmark").font(.caption)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// How full the conversation is, what it has cost, and which outside tools the assistant has.
struct StatusPopover: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("This conversation").font(.headline)
                if let usage = state.currentUsage, usage.used != nil || usage.cost != nil {
                    if let used = usage.used, let limit = usage.limit, let percent = usage.percent {
                        ProgressView(value: Double(percent), total: 100)
                            .tint(percent >= 85 ? Color.orange : Color.accentColor)
                        Text("\(percent)% full: \(UsageInfo.count(used)) of \(UsageInfo.count(limit)) tokens of the model's room")
                            .font(.callout)
                        if percent >= 85 {
                            Text("Nearly full. Type /compact to shorten it into a summary.").font(.caption).foregroundStyle(.orange)
                        }
                    } else if let used = usage.used {
                        Text("\(UsageInfo.count(used)) tokens in use").font(.callout)
                    }
                    if let cost = usage.cost, cost > 0 {
                        Text(usage.billed ? "Cost so far: \(UsageInfo.money(cost))"
                             : "Covered by your subscription (on an API key it would be \(UsageInfo.money(cost)))")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !usage.parts.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(usage.parts.prefix(6), id: \.name) { part in
                                HStack {
                                    Text(part.name).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(UsageInfo.count(part.tokens)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                } else {
                    Text("Nothing to show yet. It fills in after the first reply.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Connected tools").font(.headline)
                    if state.toolsLoading { ProgressView().controlSize(.small) }
                    Spacer()
                    Button {
                        state.loadTools()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .help("Check again")
                }
                let tools = state.currentTools
                if tools.isEmpty {
                    Text(state.toolsLoading ? "Checking…" : "No outside tools are set up for this assistant.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(ToolServer.summary(tools)).font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(tools) { tool in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle().fill(StatusPopover.colour(tool.state)).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(tool.name).font(.callout).lineLimit(1)
                                        Text(StatusPopover.words(tool)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { state.loadTools() }
    }

    static func colour(_ state: ToolServer.State) -> Color {
        switch state {
        case .connected: return .green
        case .starting: return .yellow
        case .needsSignIn: return .orange
        case .failed: return .red
        case .off: return .gray
        }
    }

    static func words(_ tool: ToolServer) -> String {
        switch tool.state {
        case .connected: return tool.tools.map { "Connected, \($0) tool\($0 == 1 ? "" : "s")" } ?? "Connected"
        case .starting: return "Still connecting"
        case .needsSignIn: return "Needs you to sign in (do that in the assistant's own settings)"
        case .failed: return tool.problem.isEmpty ? "Not working" : "Not working: \(tool.problem)"
        case .off: return "Turned off"
        }
    }
}

/// The pictures a reply points at, shown under it. Click one to open it in the code panel.
struct ReplyPicturesView: View {
    @EnvironmentObject var state: AppState
    let urls: [URL]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(urls, id: \.self) { url in
                    Button {
                        state.openPicture(url)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Group {
                                if url.isFileURL, let image = NSImage(contentsOf: url) {
                                    Image(nsImage: image).resizable().scaledToFit()
                                } else if !url.isFileURL {
                                    AsyncImage(url: url) { image in
                                        image.resizable().scaledToFit()
                                    } placeholder: {
                                        ProgressView().frame(width: 120, height: 90)
                                    }
                                } else {
                                    Image(systemName: "photo").font(.largeTitle).frame(width: 120, height: 90)
                                }
                            }
                            .frame(maxWidth: 360, maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                            Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(url.isFileURL ? "Open \(url.lastPathComponent) in the code panel" : "Open in your browser")
                }
            }
        }
    }
}
