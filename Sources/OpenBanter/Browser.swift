import AppKit
import SwiftUI
import WebKit

/// The browser built into the code panel. You can use it by hand, and the assistant can
/// look at it and operate it through the `ob` command.
@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate {
    @Published var address = ""
    @Published var title = ""
    @Published var loading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    /// What the page wrote to its console, and errors it raised. Newest last.
    @Published var console: [String] = []
    /// Reload a local page when files in the project change.
    @Published var autoReload = UserDefaults.standard.object(forKey: "browser-auto-reload") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoReload, forKey: "browser-auto-reload") }
    }

    let webView: WKWebView
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var lastProblem: String?

    /// Sends the page's console lines and errors to the app.
    private static let consoleTap = """
    (function () {
      function send(level, parts) {
        try {
          var text = Array.prototype.map.call(parts, function (x) {
            if (typeof x === "string") return x;
            if (x instanceof Error) return x.message;
            try { return JSON.stringify(x); } catch (e) { return String(x); }
          }).join(" ");
          window.webkit.messageHandlers.openbanter.postMessage({ level: level, text: text });
        } catch (e) {}
      }
      ["log", "info", "warn", "error"].forEach(function (level) {
        var original = console[level];
        console[level] = function () { send(level, arguments); original.apply(console, arguments); };
      });
      window.addEventListener("error", function (e) {
        send("error", [e.message + (e.filename ? " (" + e.filename + ":" + e.lineno + ")" : "")]);
      });
      window.addEventListener("unhandledrejection", function (e) {
        send("error", ["Unhandled promise rejection: " + (e.reason && e.reason.message ? e.reason.message : e.reason)]);
      });
    })();
    """

    /// Finds an element by a CSS selector, or by its visible words when written as `text=Sign in`.
    static let finder = """
    function obFind(target) {
      if (target.indexOf("text=") === 0) {
        var wanted = target.slice(5).trim().toLowerCase();
        var all = Array.prototype.slice.call(document.querySelectorAll("a,button,input,select,textarea,label,summary,[role=button],[role=link],[role=tab],[onclick]"));
        function words(e) { return (e.innerText || e.value || e.getAttribute("aria-label") || e.placeholder || "").trim().toLowerCase(); }
        return all.filter(function (e) { return words(e) === wanted; })[0] || all.filter(function (e) { return words(e).indexOf(wanted) >= 0; })[0] || null;
      }
      return document.querySelector(target);
    }
    function obName(e) {
      var words = (e.innerText || e.value || e.getAttribute("aria-label") || e.placeholder || "").trim().replace(/\\s+/g, " ").slice(0, 60);
      return "<" + e.tagName.toLowerCase() + (e.id ? "#" + e.id : "") + ">" + (words ? " \\"" + words + "\\"" : "");
    }
    """

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: BrowserModel.consoleTap, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration)
        super.init()
        configuration.userContentController.add(self, name: "openbanter")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
    }

    var isBlank: Bool { webView.url == nil }

    /// Turns what was typed into an address: a full address, a local server like localhost:3000, a file, or a site name.
    static func url(from text: String, relativeTo folder: String) -> URL? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        if typed.hasPrefix("/") || typed.hasPrefix("~") {
            return URL(fileURLWithPath: (typed as NSString).expandingTildeInPath)
        }
        if typed.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil { return URL(string: typed) }
        if typed.range(of: "^(localhost|127\\.0\\.0\\.1|0\\.0\\.0\\.0|\\[::1\\])(:\\d+)?(/.*)?$", options: .regularExpression) != nil {
            return URL(string: "http://" + typed)
        }
        let inFolder = (folder as NSString).appendingPathComponent(typed)
        if !folder.isEmpty, FileManager.default.fileExists(atPath: inFolder) { return URL(fileURLWithPath: inFolder) }
        if typed.contains("."), !typed.contains(" ") { return URL(string: "https://" + typed) }
        return nil
    }

    @discardableResult
    func go(_ text: String, relativeTo folder: String = "") -> Bool {
        guard let url = BrowserModel.url(from: text, relativeTo: folder) else { return false }
        lastProblem = nil
        console = []
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        } else {
            webView.load(URLRequest(url: url))
        }
        address = url.absoluteString
        loading = true
        return true
    }

    func reload() {
        guard !isBlank else { return }
        lastProblem = nil
        loading = true
        webView.reload()
    }

    /// Files in the project changed: refresh a page that is served from this Mac.
    func filesChanged() {
        guard autoReload, !loading, let url = webView.url else { return }
        let local = url.isFileURL || ["localhost", "127.0.0.1", "0.0.0.0", "::1"].contains(url.host ?? "")
        if local { webView.reload() }
    }

    /// Waits until the page has finished loading (or failed), up to `seconds`.
    func waitForLoad(seconds: Double = 30) async {
        guard loading else { return }
        let deadline = Date().addingTimeInterval(seconds)
        while loading, Date() < deadline { try? await Task.sleep(nanoseconds: 100_000_000) }
        // Give the page a moment to run its first scripts, so early console lines and errors are in.
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    /// Runs JavaScript in the page with named arguments and returns what it returns, as text.
    func run(_ body: String, _ arguments: [String: Any] = [:]) async -> (value: String, failed: Bool) {
        do {
            let result = try await webView.callAsyncJavaScript(BrowserModel.finder + body, arguments: arguments, in: nil, contentWorld: .page)
            switch result {
            case nil: return ("", false)
            // The page answering "nothing" (null) is not a result.
            case is NSNull: return ("", false)
            case let text as String: return (text, false)
            case let other?:
                if JSONSerialization.isValidJSONObject(other), let data = try? JSONSerialization.data(withJSONObject: other, options: [.prettyPrinted]) {
                    return (String(data: data, encoding: .utf8) ?? "\(other)", false)
                }
                return ("\(other)", false)
            }
        } catch {
            let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            return (detail ?? error.localizedDescription, true)
        }
    }

    /// Saves a picture of the page as it looks now and returns the file.
    func snapshot() async -> URL? {
        guard let image = try? await webView.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        let folder = Attachment.folder.appendingPathComponent("browser")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HH.mm.ss.SSS"
        let url = folder.appendingPathComponent("page-\(stamp.string(from: Date())).png")
        return (try? png.write(to: url)) != nil ? url : nil
    }

    private func note(_ text: String) {
        console.append(text)
        if console.count > 300 { console.removeFirst(console.count - 300) }
    }

    private func settled() {
        loading = false
        title = webView.title ?? ""
        // After a failed load the address stays the one that was asked for, not the page still showing.
        if lastProblem == nil, let url = webView.url { address = url.absoluteString }
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    // MARK: WebKit callbacks

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let level = body["level"] as? String ?? "log"
        let text = body["text"] as? String ?? ""
        Task { @MainActor in self.note("[\(level)] \(text)") }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        settled()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        if (error as NSError).code != NSURLErrorCancelled {
            lastProblem = error.localizedDescription
            note("[error] The page could not be loaded: \(error.localizedDescription)")
        }
        settled()
    }

    /// Links that ask for a new window open in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    /// A page's alert box must not block the assistant; note what it said and carry on.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        note("[alert] \(message)")
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        note("[confirm, answered OK] \(message)")
        return true
    }
}

/// Shows the one browser the model owns, wherever the tab is drawn.
private struct BrowserPage: NSViewRepresentable {
    let browser: BrowserModel

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        attach(to: holder)
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if browser.webView.superview !== holder { attach(to: holder) }
    }

    private func attach(to holder: NSView) {
        let page = browser.webView
        page.removeFromSuperview()
        page.frame = holder.bounds
        page.autoresizingMask = [.width, .height]
        holder.addSubview(page)
    }
}

struct BrowserTab: View {
    @ObservedObject var browser: BrowserModel
    let folder: String
    @State private var typed = ""
    @State private var showConsole = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).help("Back")
                Button { browser.webView.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!browser.canGoForward).help("Forward")
                Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(browser.isBlank).help("Reload")
                TextField("localhost:3000, a web address, or a file in this project", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !browser.go(typed, relativeTo: folder) { NSSound.beep() } }
                if browser.loading { ProgressView().controlSize(.small) }
                Toggle(isOn: $browser.autoReload) { Image(systemName: "arrow.triangle.2.circlepath") }
                    .toggleStyle(.button)
                    .help("Reload a local page when files in the project change")
                Button { showConsole.toggle() } label: {
                    Label("\(problems)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(problems > 0 ? Color.red : Color.secondary)
                }
                .help("Show what the page wrote to its console")
            }
            .buttonStyle(.borderless)
            .padding(8)
            Divider()
            if browser.isBlank {
                VStack(spacing: 8) {
                    Image(systemName: "globe").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Type an address above, or ask the assistant to open a page.")
                        .foregroundStyle(.secondary)
                    Text("For a site you are building, try localhost and its port, for example localhost:3000.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BrowserPage(browser: browser)
            }
            if showConsole {
                Divider()
                ScrollView {
                    Text(browser.console.isEmpty ? "The page has written nothing to its console." : browser.console.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(height: 130)
                .defaultScrollAnchor(.bottom)
            }
        }
        .onChange(of: browser.address) { _, value in typed = value }
        .onAppear { typed = browser.address }
    }

    private var problems: Int { browser.console.filter { $0.hasPrefix("[error]") }.count }
}
