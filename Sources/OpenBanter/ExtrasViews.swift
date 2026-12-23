import SwiftUI

/// What the assistant's helpers are doing: one line each, above the message box. Click one for the detail.
struct HelpersStrip: View {
    @EnvironmentObject var state: AppState
    @State private var open = true
    @State private var showing: HelperTask?

    var body: some View {
        let helpers = state.shownHelpers
        let working = helpers.filter { $0.status == .working }.count
        VStack(alignment: .leading, spacing: 0) {
            Button {
                open.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                    if working > 0 { ProgressView().controlSize(.mini) } else { Image(systemName: "checkmark.circle").foregroundStyle(.secondary) }
                    Text(HelpersStrip.summary(helpers)).font(.callout.weight(.medium))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .help("Helpers the assistant started for parts of the job. The conversation carries on while they work.")
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(helpers) { helper in
                            Button {
                                showing = helper
                            } label: {
                                HelperRow(helper: helper)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 132)
            }
        }
        .background(Color.secondary.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
        .sheet(item: $showing) { helper in
            HelperDetail(helper: helper)
        }
    }

    static func summary(_ helpers: [HelperTask]) -> String {
        let working = helpers.filter { $0.status == .working }.count
        let done = helpers.filter { $0.status == .done }.count
        let other = helpers.count - working - done
        var parts: [String] = []
        if working > 0 { parts.append("\(working) helper\(working == 1 ? "" : "s") working") }
        if done > 0 { parts.append("\(done) finished") }
        if other > 0 { parts.append("\(other) stopped or failed") }
        return parts.joined(separator: " · ")
    }
}

struct HelperRow: View {
    let helper: HelperTask

    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch helper.status {
                case .working: ProgressView().controlSize(.mini)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .stopped: Image(systemName: "stop.circle").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16)
            Text(helper.title).font(.callout).lineLimit(1)
            Text(helper.kind).font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Color.secondary.opacity(0.15), in: Capsule())
            if helper.background {
                Text("background").font(.caption2).foregroundStyle(.secondary)
            }
            if !helper.detail.isEmpty, helper.status == .working {
                Text(helper.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(HelperRow.elapsed(helper, now: context.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    static func elapsed(_ helper: HelperTask, now: Date) -> String {
        let seconds = max(0, Int((helper.ended ?? now).timeIntervalSince(helper.started)))
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

/// What one helper was asked and what it has said.
struct HelperDetail: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let helper: HelperTask
    @State private var text = "Loading…"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(helper.title).font(.headline)
                Text(helper.kind).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(helper.status == .working ? "Working" : helper.status.rawValue.capitalized)
                    .font(.caption.weight(.medium)).foregroundStyle(helper.status == .working ? Color.accentColor : .secondary)
            }
            ScrollView {
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 180, maxHeight: 380)
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Refresh") { Task { text = await state.helperTranscript(helper) } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task { text = await state.helperTranscript(helper) }
    }
}

/// The commands that match what is being typed after a slash.
struct SlashMenu: View {
    @EnvironmentObject var state: AppState
    let commands: [SlashCommand]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commands.prefix(60)) { command in
                    Button {
                        state.choose(command)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("/" + command.name).font(.system(.callout, design: .monospaced).weight(.medium))
                            if !command.hint.isEmpty {
                                Text(command.hint).font(.system(.caption, design: .monospaced)).foregroundStyle(.tertiary)
                            }
                            Text(command.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(SlashMenu.label(command.kind)).font(.caption2).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 190)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }

    static func label(_ kind: SlashCommand.Kind) -> String {
        switch kind {
        case .app: return "OpenBanter"
        case .command: return "command"
        case .skill: return "skill"
        }
    }
}

/// The assistant's plan, waiting for a decision before anything is changed.
struct PlanReviewView: View {
    @EnvironmentObject var state: AppState
    let review: PlanReview
    @State private var changes = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The assistant's plan").font(.headline)
            Text("Nothing has been changed yet. Approve it to let the assistant start, or say what should be different.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                Text(PlanReviewView.rendered(review.plan))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, maxHeight: 420)
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            TextField("What should change? (optional)", text: $changes, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Not Now") { state.answerPlan(approve: false) }
                    .help("The assistant stops here and waits. Nothing is changed.")
                Spacer()
                Button("Ask for Changes") { state.answerPlan(approve: false, changes: changes) }
                    .disabled(changes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Approve and Start") { state.answerPlan(approve: true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
        .interactiveDismissDisabled()
    }

    static func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
