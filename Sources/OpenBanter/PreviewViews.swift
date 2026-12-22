import AppKit
import PDFKit
import Quartz
import SwiftUI
import WebKit

/// Shows a web page: either one the app built (Markdown, notebook, table) or an HTML file from the project.
struct WebPreview: NSViewRepresentable {
    enum Content: Equatable {
        case built(html: String, scripts: Bool, folder: String)
        case file(path: String, root: String, text: String)

        var key: String {
            switch self {
            case .built(_, _, let folder): return folder
            case .file(let path, _, _): return path
            }
        }
    }

    let content: Content
    /// Identifies the file, so a reload of the same file keeps your place.
    let path: String
    var onOpenFile: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let state = context.coordinator
        state.onOpenFile = onOpenFile
        guard state.content != content else { return }
        let samePage = state.path == path
        state.content = content
        state.path = path
        let load = {
            switch content {
            case .built(let html, let scripts, let folder):
                state.scripts = scripts
                view.loadHTMLString(html, baseURL: URL(fileURLWithPath: folder, isDirectory: true))
            case .file(let file, let root, _):
                state.scripts = true
                view.loadFileURL(URL(fileURLWithPath: file), allowingReadAccessTo: URL(fileURLWithPath: root.isEmpty ? "/" : root, isDirectory: true))
            }
        }
        if samePage {
            // The file changed on disk: reload it and return to where you were reading.
            view.evaluateJavaScript("window.scrollY") { value, _ in
                state.restore = value as? Double
                load()
            }
        } else {
            state.restore = nil
            load()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var content: Content?
        var path: String?
        var scripts = false
        var restore: Double?
        var onOpenFile: ((String) -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            preferences.allowsContentJavaScript = scripts
            guard action.navigationType == .linkActivated, let url = action.request.url else {
                decisionHandler(.allow, preferences)
                return
            }
            if url.isFileURL {
                var here = webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                var there = URLComponents(url: url, resolvingAgainstBaseURL: false)
                here?.fragment = nil
                let jump = there?.fragment != nil
                there?.fragment = nil
                // A link to another spot on the same page just scrolls.
                if jump, here?.path == there?.path {
                    decisionHandler(.allow, preferences)
                    return
                }
                if FileManager.default.fileExists(atPath: url.path) { onOpenFile?(url.path) }
            } else if ["http", "https", "mailto"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel, preferences)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let restore else { return }
            self.restore = nil
            webView.evaluateJavaScript("window.scrollTo(0, \(restore))", completionHandler: nil)
        }
    }
}

struct PDFPreview: NSViewRepresentable {
    let path: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .windowBackgroundColor
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        let changed = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard context.coordinator.path != path || context.coordinator.changed != changed else { return }
        let samePath = context.coordinator.path == path
        let page = view.currentPage.flatMap { view.document?.index(for: $0) }
        context.coordinator.path = path
        context.coordinator.changed = changed
        view.document = PDFDocument(url: URL(fileURLWithPath: path))
        if samePath, let page, let document = view.document, page < document.pageCount, let target = document.page(at: page) {
            view.go(to: target)
        }
    }

    final class Coordinator {
        var path: String?
        var changed: Date?
    }
}

/// Pictures, Office files, audio and video, shown the way Finder's Quick Look shows them.
struct QuickLookPreview: NSViewRepresentable {
    let path: String

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        let url = URL(fileURLWithPath: path) as NSURL
        if (view.previewItem as? NSURL) != url { view.previewItem = url }
    }
}
