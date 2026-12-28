import AppKit
import SwiftUI

extension SelfTest {
    /// `--snapshots <folder>` draws a few screens to pictures, so their layout can be looked at without opening the app.
    @MainActor
    static func snapshots(to folder: String) async {
        AppState.savesLinks = false
        let state = AppState()
        let claudeModel = ModelInfo(json: ["id": "claude-opus-5-6", "providerID": "anthropic", "name": "Claude Opus 5.6"])!
        let other = ModelInfo(json: ["id": "glm", "providerID": "fireworks", "name": "GLM 5.3", "limit": ["context": 200_000]])!
        state.models = [claudeModel, other]
        let here = SessionInfo(claude: ClaudeConversation(id: "here", title: "Parser rewrite and the failing import tests", directory: "/tmp", updated: Date(), modelID: "claude-opus-5-6"))
        let there = SessionInfo(json: ["id": "there", "title": "Parser rewrite", "location": ["directory": "/tmp"], "model": ["id": "glm", "providerID": "fireworks"]])!
        state.sessions = [here, there]
        state.book.links = [HandoverLink(a: "here", b: "there")]

        func job(_ existing: SessionInfo?, _ whole: Int, _ phase: HandoverJob.Phase, waiting: String? = nil) -> HandoverJob {
            let job = HandoverJob(source: here, model: other, effort: nil, unanswered: waiting, files: [], existing: existing)
            job.messages = 214
            job.newMessages = existing == nil ? 0 : 6
            job.sizing = .init(whole: whole, room: 128_000)
            job.newSizing = existing == nil ? nil : .init(whole: 4_200, room: 61_000)
            job.phase = phase
            return job
        }
        func draw(_ view: some View, _ name: String, dark: Bool = false) {
            let host = NSHostingView(rootView: view.environmentObject(state).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: picture)
            try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        draw(HandoverSheet(job: job(nil, 84_000, .asking)), "carry-fits")
        draw(HandoverSheet(job: job(there, 610_000, .asking)), "carry-linked-too-long", dark: true)
        draw(HandoverSheet(job: job(nil, 610_000, .working(done: 7, of: 31))), "carry-working")
        draw(HandoverSheet(job: job(nil, 0, .failed("The conversation is too long for this model as it is, and condensing the oldest part failed. Nothing was sent to a new session."))), "carry-failed")
        state.selectedID = "here"
        draw(LinkStrip().frame(width: 560), "link-strip")
    }
}
