import Foundation

/// Turns Markdown, notebooks and tables into a web page the app can show.
/// Written here rather than pulled from a library, so the app has nothing to download.
enum Page {
    static let style = """
    :root { color-scheme: light dark; }
    body { font: 14px/1.55 -apple-system, BlinkMacSystemFont, sans-serif; margin: 0; padding: 18px 24px 40px; color: #1f2328; background: #ffffff; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.3em 0 0.5em; }
    h1 { font-size: 1.8em; border-bottom: 1px solid #d0d7de; padding-bottom: 0.25em; }
    h2 { font-size: 1.4em; border-bottom: 1px solid #d0d7de; padding-bottom: 0.25em; }
    h3 { font-size: 1.15em; }
    p, ul, ol, pre, table, blockquote { margin: 0 0 0.9em; }
    a { color: #0969da; text-decoration: none; } a:hover { text-decoration: underline; }
    code { font: 12.5px ui-monospace, SFMono-Regular, Menlo, monospace; background: rgba(130,130,130,0.16); padding: 0.1em 0.35em; border-radius: 4px; }
    pre { font: 12.5px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; background: rgba(130,130,130,0.12); padding: 10px 12px; border-radius: 6px; overflow-x: auto; }
    pre code { background: none; padding: 0; }
    blockquote { border-left: 3px solid #d0d7de; padding: 0 0 0 12px; color: #59636e; }
    table { border-collapse: collapse; display: block; overflow-x: auto; max-width: 100%; }
    th, td { border: 1px solid #d0d7de; padding: 4px 10px; text-align: left; vertical-align: top; }
    th { background: rgba(130,130,130,0.14); }
    img, svg { max-width: 100%; height: auto; }
    hr { border: 0; border-top: 1px solid #d0d7de; margin: 1.4em 0; }
    li > p { margin: 0 0 0.4em; }
    .note { color: #59636e; font-size: 12.5px; margin-bottom: 10px; }
    .cell { margin: 0 0 14px; }
    .code { border-left: 3px solid #0969da55; padding-left: 10px; }
    .count { color: #59636e; font: 11px ui-monospace, Menlo, monospace; margin-bottom: 2px; }
    .in { margin-bottom: 6px; }
    .out { background: none; padding: 2px 0 2px 2px; margin-bottom: 6px; white-space: pre-wrap; word-break: break-word; }
    .err { color: #cf222e; }
    .rich { overflow-x: auto; margin-bottom: 6px; }
    table.data { font: 12px ui-monospace, Menlo, monospace; display: table; white-space: nowrap; }
    table.data th { position: sticky; top: 0; background: #eaeef2; }
    table.data td.n { color: #59636e; text-align: right; }
    @media (prefers-color-scheme: dark) {
      body { color: #e6edf3; background: #1e1e1e; }
      a { color: #4493f8; }
      h1, h2 { border-color: #3d444d; }
      th, td, blockquote, hr { border-color: #3d444d; }
      blockquote, .note, .count, table.data td.n { color: #9198a1; }
      table.data th { background: #2d333b; }
      .err { color: #ff7b72; }
    }
    """

    static func wrap(_ body: String) -> String {
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><style>\(style)</style></head><body>\(body)</body></html>"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func replace(_ text: String, _ pattern: String, options: NSRegularExpression.Options = [], _ transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let source = text as NSString
        var result = ""
        var position = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: position, length: match.range.location - position))
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            result += transform(groups)
            position = NSMaxRange(match.range)
        }
        return result + source.substring(from: position)
    }

    /// Pictures stored next to the file are put inside the page itself, so they always show.
    static func embedPictures(_ html: String, folder: String) -> String {
        let kinds = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                     "svg": "image/svg+xml", "webp": "image/webp", "bmp": "image/bmp"]
        return replace(html, "(<img\\b[^>]*?\\ssrc=\")([^\"]+)(\")", options: [.caseInsensitive]) { groups in
            let source = groups[2]
            if source.hasPrefix("http:") || source.hasPrefix("https:") || source.hasPrefix("data:") || source.hasPrefix("//") { return groups[0] }
            let clean = (source.components(separatedBy: "?").first ?? source).removingPercentEncoding ?? source
            let path = clean.hasPrefix("/") ? clean : (folder as NSString).appendingPathComponent(clean)
            guard let kind = kinds[(path as NSString).pathExtension.lowercased()],
                  let data = FileManager.default.contents(atPath: path), data.count < 30_000_000
            else { return groups[0] }
            return groups[1] + "data:\(kind);base64,\(data.base64EncodedString())" + groups[3]
        }
    }
}

enum Markdown {
    static func page(_ text: String, folder: String) -> String {
        Page.wrap(Page.embedPictures(body(text), folder: folder))
    }

    static func body(_ text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
            .components(separatedBy: "\n")
        var head = ""
        // Settings block at the top of some documents.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            head = "<pre class=\"note\">" + Page.escape(lines[1..<end].joined(separator: "\n")) + "</pre>"
            lines = Array(lines[(end + 1)...])
        }
        return head + blocks(lines)
    }

    // MARK: Blocks

    private struct Marker {
        let indent: Int
        let ordered: Bool
        let width: Int
        let rest: String
        let start: Int
    }

    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }

    private static func marker(_ line: String) -> Marker? {
        let spaces = indent(line)
        let text = line.dropFirst(spaces)
        guard let first = text.first else { return nil }
        if "-*+".contains(first) {
            let after = text.dropFirst()
            guard after.first == " " else { return nil }
            return Marker(indent: spaces, ordered: false, width: 2, rest: String(after.dropFirst()), start: 1)
        }
        let digits = text.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 10 else { return nil }
        let after = text.dropFirst(digits.count)
        guard let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " else { return nil }
        return Marker(indent: spaces, ordered: true, width: digits.count + 2, rest: String(after.dropFirst(2)), start: Int(digits) ?? 1)
    }

    private static func isFence(_ trimmed: String) -> Bool { trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func isHeading(_ trimmed: String) -> Bool {
        let hashes = trimmed.prefix { $0 == "#" }.count
        return hashes >= 1 && hashes <= 6 && (trimmed.count == hashes || trimmed.dropFirst(hashes).first == " ")
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.contains(":") || trimmed.count >= 3 else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) } && trimmed.contains("|")
    }

    private static func startsBlock(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return isFence(trimmed) || isHeading(trimmed) || isRule(trimmed) || trimmed.hasPrefix(">") || marker(line) != nil
    }

    private static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        return trimmed.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    static func blocks(_ lines: [String]) -> String {
        var html = ""
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }
            if isFence(trimmed) {
                let fence = String(trimmed.prefix(3))
                let lead = indent(line)
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(String(lines[index].dropFirst(min(lead, indent(lines[index])))))
                    index += 1
                }
                index += 1
                html += "<pre><code>" + Page.escape(code.joined(separator: "\n")) + "</code></pre>\n"
                continue
            }
            if isHeading(trimmed) {
                let level = trimmed.prefix { $0 == "#" }.count
                var title = trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)
                while title.hasSuffix("#") { title.removeLast() }
                title = title.trimmingCharacters(in: .whitespaces)
                let anchor = title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }.replacingOccurrences(of: " ", with: "-")
                html += "<h\(level) id=\"\(Page.escape(anchor))\">\(inline(title))</h\(level)>\n"
                index += 1
                continue
            }
            if isRule(trimmed) {
                html += "<hr>\n"
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                var quoted: [String] = []
                while index < lines.count {
                    let current = lines[index].trimmingCharacters(in: .whitespaces)
                    if current.hasPrefix(">") {
                        var rest = current.dropFirst()
                        if rest.first == " " { rest = rest.dropFirst() }
                        quoted.append(String(rest))
                    } else if current.isEmpty || startsBlock(lines[index]) {
                        break
                    } else {
                        quoted.append(current)
                    }
                    index += 1
                }
                html += "<blockquote>" + blocks(quoted) + "</blockquote>\n"
                continue
            }
            if trimmed.contains("|"), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                let header = cells(line)
                let alignment = cells(lines[index + 1]).map { cell -> String in
                    if cell.hasPrefix(":") && cell.hasSuffix(":") { return " style=\"text-align:center\"" }
                    return cell.hasSuffix(":") ? " style=\"text-align:right\"" : ""
                }
                index += 2
                var table = "<table><thead><tr>"
                for (column, cell) in header.enumerated() {
                    table += "<th\(column < alignment.count ? alignment[column] : "")>\(inline(cell))</th>"
                }
                table += "</tr></thead><tbody>"
                while index < lines.count, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    table += "<tr>"
                    for (column, cell) in cells(lines[index]).enumerated() {
                        table += "<td\(column < alignment.count ? alignment[column] : "")>\(inline(cell))</td>"
                    }
                    table += "</tr>"
                    index += 1
                }
                html += table + "</tbody></table>\n"
                continue
            }
            if let first = marker(line) {
                html += list(lines, &index, first: first)
                continue
            }
            if trimmed.hasPrefix("<"), trimmed.range(of: "^</?[A-Za-z!]", options: .regularExpression) != nil {
                // HTML written straight into the document is passed through as it is.
                var raw: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    raw.append(lines[index])
                    index += 1
                }
                html += raw.joined(separator: "\n") + "\n"
                continue
            }
            var paragraph: [String] = []
            while index < lines.count {
                let current = lines[index]
                let currentTrimmed = current.trimmingCharacters(in: .whitespaces)
                if currentTrimmed.isEmpty { break }
                if !paragraph.isEmpty {
                    // A line of === or --- under text makes that text a heading.
                    if currentTrimmed.allSatisfy({ $0 == "=" }) || (currentTrimmed.allSatisfy({ $0 == "-" }) && currentTrimmed.count >= 2) {
                        let level = currentTrimmed.first == "=" ? 1 : 2
                        html += "<h\(level)>\(inline(paragraph.joined(separator: " ")))</h\(level)>\n"
                        paragraph = []
                        index += 1
                        break
                    }
                    if startsBlock(current) { break }
                }
                paragraph.append(currentTrimmed)
                index += 1
            }
            if !paragraph.isEmpty {
                html += "<p>" + paragraph.map { inline($0) }.joined(separator: "\n") + "</p>\n"
            }
        }
        return html
    }

    private static func list(_ lines: [String], _ index: inout Int, first: Marker) -> String {
        var items: [String] = []
        while index < lines.count, let current = marker(lines[index]),
              current.ordered == first.ordered, abs(current.indent - first.indent) <= 1 {
            var body = [current.rest]
            index += 1
            while index < lines.count {
                let line = lines[index]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    var next = index
                    while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                    if next < lines.count, indent(lines[next]) > current.indent + 1 {
                        body.append("")
                        index += 1
                        continue
                    }
                    break
                }
                if indent(line) > current.indent + 1 {
                    body.append(String(line.dropFirst(min(indent(line), current.indent + current.width))))
                    index += 1
                    continue
                }
                if startsBlock(line) { break }
                body.append(line.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            var box = ""
            if body[0].hasPrefix("[ ] ") || body[0].hasPrefix("[x] ") || body[0].hasPrefix("[X] ") {
                box = "<input type=\"checkbox\" disabled\(body[0].hasPrefix("[ ]") ? "" : " checked")> "
                body[0] = String(body[0].dropFirst(4))
            }
            var inner = blocks(body).trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.components(separatedBy: "<p>").count == 2, inner.hasPrefix("<p>"), let close = inner.range(of: "</p>") {
                inner.removeSubrange(close)
                inner.removeFirst(3)
            }
            items.append("<li>\(box)\(inner)</li>")
            // Blank lines between items do not end the list.
            var next = index
            while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
            if next < lines.count, let following = marker(lines[next]), following.ordered == first.ordered, abs(following.indent - first.indent) <= 1 {
                index = next
            }
        }
        let tag = first.ordered ? "ol" : "ul"
        let start = first.ordered && first.start != 1 ? " start=\"\(first.start)\"" : ""
        return "<\(tag)\(start)>\n" + items.joined(separator: "\n") + "\n</\(tag)>\n"
    }

    // MARK: Text inside a line

    static func inline(_ text: String) -> String {
        var kept: [String] = []
        func keep(_ html: String) -> String {
            kept.append(html)
            return "\u{2}\(kept.count - 1)\u{3}"
        }
        func emphasis(_ input: String) -> String {
            var s = input
            s = Page.replace(s, "\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*") { "<strong>\($0[1])</strong>" }
            s = Page.replace(s, "(?<![\\w_])__(?=\\S)(.+?)(?<=\\S)__(?![\\w_])") { "<strong>\($0[1])</strong>" }
            s = Page.replace(s, "(?<![\\*\\w])\\*(?=[^\\s\\*])(.+?)(?<=[^\\s\\*])\\*(?!\\*)") { "<em>\($0[1])</em>" }
            s = Page.replace(s, "(?<![\\w_])_(?=[^\\s_])(.+?)(?<=[^\\s_])_(?![\\w_])") { "<em>\($0[1])</em>" }
            s = Page.replace(s, "~~(?=\\S)(.+?)(?<=\\S)~~") { "<del>\($0[1])</del>" }
            return s
        }
        func safe(_ input: String) -> String {
            var s = Page.replace(input, "&(?![A-Za-z#][A-Za-z0-9]*;)") { _ in "&amp;" }
            s = Page.replace(s, "<(?![A-Za-z/!])") { _ in "&lt;" }
            return s
        }

        var s = text
        s = Page.replace(s, "(`+)(.+?)\\1") { keep("<code>" + Page.escape($0[2].trimmingCharacters(in: .whitespaces)) + "</code>") }
        s = Page.replace(s, "\\\\([\\\\`*_{}\\[\\]()#+\\-.!|<>~])") { keep(Page.escape($0[1])) }
        s = Page.replace(s, "!\\[([^\\]]*)\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+[\"'][^\"']*[\"'])?\\s*\\)") {
            keep("<img alt=\"\(Page.escape($0[1]))\" src=\"\(Page.escape($0[2]))\">")
        }
        s = Page.replace(s, "\\[((?:[^\\[\\]]|\\[[^\\]]*\\])+)\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+[\"'][^\"']*[\"'])?\\s*\\)") {
            keep("<a href=\"\(Page.escape($0[2]))\">") + emphasis(safe($0[1])) + keep("</a>")
        }
        s = Page.replace(s, "<((?:https?://|mailto:)[^>\\s]+)>") { keep("<a href=\"\(Page.escape($0[1]))\">\(Page.escape($0[1]))</a>") }
        // Any HTML tags written in the text stay as they are, untouched by the steps below.
        s = Page.replace(s, "</?[A-Za-z][^<>]*>") { keep($0[0]) }
        s = Page.replace(s, "(?<![\"=>\\w])https?://[^\\s<>\u{2}\u{3}]+[^\\s<>.,;:!?)\\]\u{2}\u{3}]") {
            keep("<a href=\"\(Page.escape($0[0]))\">\(Page.escape($0[0]))</a>")
        }
        s = emphasis(safe(s))
        if s.hasSuffix("  ") || s.hasSuffix("\\") { s = s.trimmingCharacters(in: CharacterSet(charactersIn: " \\")) + "<br>" }
        // Put the protected pieces back. Done repeatedly because a kept piece can hold another.
        for _ in 0..<4 where s.contains("\u{2}") {
            s = Page.replace(s, "\u{2}(\\d+)\u{3}") { Int($0[1]).flatMap { $0 < kept.count ? kept[$0] : nil } ?? "" }
        }
        return s
    }
}

enum Notebook {
    private static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let parts = value as? [String] { return parts.joined() }
        return ""
    }

    private static func plain(_ text: String) -> String {
        Page.escape(text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression))
    }

    static func page(_ data: Data, folder: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var cells = json["cells"] as? [[String: Any]] ?? []
        // Very old notebooks keep their cells one level down.
        if cells.isEmpty, let sheets = json["worksheets"] as? [[String: Any]] {
            cells = sheets.flatMap { $0["cells"] as? [[String: Any]] ?? [] }
        }
        var html = ""
        if cells.isEmpty { html += "<p class=\"note\">This notebook has no cells.</p>" }
        for cell in cells {
            let source = text(cell["source"] ?? cell["input"])
            switch cell["cell_type"] as? String {
            case "markdown":
                var body = Markdown.body(source)
                // Pictures pasted into a notebook are stored inside the cell.
                if let attachments = cell["attachments"] as? [String: [String: Any]] {
                    for (name, kinds) in attachments {
                        guard let (kind, content) = kinds.first.map({ ($0.key, text($0.value)) }) else { continue }
                        body = body.replacingOccurrences(of: "src=\"attachment:\(Page.escape(name))\"",
                                                         with: "src=\"data:\(kind);base64,\(content.filter { !$0.isWhitespace })\"")
                    }
                }
                html += "<div class=\"cell\">\(Page.embedPictures(body, folder: folder))</div>\n"
            case "code":
                let count = (cell["execution_count"] ?? cell["prompt_number"]) as? Int
                html += "<div class=\"cell code\"><div class=\"count\">[\(count.map(String.init) ?? " ")]</div>"
                html += "<pre class=\"in\"><code>\(Page.escape(source))</code></pre>"
                for output in cell["outputs"] as? [[String: Any]] ?? [] { html += render(output) }
                html += "</div>\n"
            case "heading":
                let level = cell["level"] as? Int ?? 1
                html += "<h\(level)>\(Markdown.inline(source))</h\(level)>\n"
            default:
                if !source.isEmpty { html += "<div class=\"cell\"><pre>\(Page.escape(source))</pre></div>\n" }
            }
        }
        return Page.wrap(html)
    }

    private static func render(_ output: [String: Any]) -> String {
        switch output["output_type"] as? String {
        case "stream":
            let failed = output["name"] as? String == "stderr"
            return "<pre class=\"out\(failed ? " err" : "")\">\(plain(text(output["text"])))</pre>"
        case "error", "pyerr":
            var trace = (output["traceback"] as? [String] ?? []).joined(separator: "\n")
            if trace.isEmpty { trace = "\(output["ename"] as? String ?? "Error"): \(output["evalue"] as? String ?? "")" }
            return "<pre class=\"out err\">\(plain(trace))</pre>"
        case "display_data", "execute_result", "pyout":
            // Newer notebooks put the content under "data"; old ones put it straight on the output.
            let content = output["data"] as? [String: Any] ?? output
            func encoded(_ key: String, _ old: String) -> String? {
                let value = text(content[key] ?? content[old]).filter { !$0.isWhitespace }
                return value.isEmpty ? nil : value
            }
            if let picture = encoded("image/png", "png") { return "<div class=\"rich\"><img src=\"data:image/png;base64,\(picture)\"></div>" }
            if let picture = encoded("image/jpeg", "jpeg") { return "<div class=\"rich\"><img src=\"data:image/jpeg;base64,\(picture)\"></div>" }
            if let picture = encoded("image/gif", "gif") { return "<div class=\"rich\"><img src=\"data:image/gif;base64,\(picture)\"></div>" }
            let drawing = text(content["image/svg+xml"] ?? content["svg"])
            if !drawing.isEmpty { return "<div class=\"rich\">\(drawing)</div>" }
            let web = text(content["text/html"] ?? content["html"])
            if !web.isEmpty { return "<div class=\"rich\">\(web)</div>" }
            let marked = text(content["text/markdown"])
            if !marked.isEmpty { return "<div class=\"rich\">\(Markdown.body(marked))</div>" }
            let formula = text(content["text/latex"] ?? content["latex"])
            if !formula.isEmpty { return "<pre class=\"out\">\(Page.escape(formula))</pre>" }
            if let object = content["application/json"],
               let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .fragmentsAllowed]),
               let string = String(data: pretty, encoding: .utf8) {
                return "<pre class=\"out\">\(Page.escape(string))</pre>"
            }
            let words = text(content["text/plain"] ?? content["text"])
            if !words.isEmpty { return "<pre class=\"out\">\(plain(words))</pre>" }
            let kinds = content.keys.filter { $0.contains("/") }.sorted().joined(separator: ", ")
            return "<p class=\"note\">An output of a kind that can't be shown here\(kinds.isEmpty ? "" : " (\(kinds))").</p>"
        default:
            return ""
        }
    }
}

enum Table {
    /// Most rows drawn as a table. The Source view always has every row.
    static let shownRows = 5_000

    static func parse(_ text: String, separator: Character, limit: Int) -> (rows: [[String]], total: Int) {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var total = 0
        var characters = text.makeIterator()
        var held: Character?
        func finishRow() {
            row.append(field)
            field = ""
            if !(row.count == 1 && row[0].isEmpty) {
                total += 1
                if rows.count < limit { rows.append(row) }
            }
            row = []
        }
        while let character = held ?? characters.next() {
            held = nil
            if quoted {
                if character == "\"" {
                    if let next = characters.next() {
                        if next == "\"" { field.append("\"") } else {
                            quoted = false
                            held = next
                        }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"" && field.isEmpty {
                quoted = true
            } else if character == separator {
                row.append(field)
                field = ""
            } else if character == "\n" || character == "\r\n" {
                finishRow()
            } else if character != "\r" {
                field.append(character)
            }
        }
        if !field.isEmpty || !row.isEmpty { finishRow() }
        return (rows, total)
    }

    static func page(_ text: String, separator: Character) -> String {
        let parsed = parse(text, separator: separator, limit: shownRows + 1)
        guard let header = parsed.rows.first else { return Page.wrap("<p class=\"note\">This file is empty.</p>") }
        let dataRows = parsed.total - 1
        var html = "<p class=\"note\">\(dataRows) rows, \(header.count) columns"
        if parsed.total > parsed.rows.count { html += ". Showing the first \(parsed.rows.count - 1); switch to Source to see every row" }
        html += ".</p><table class=\"data\"><thead><tr><th></th>"
        for cell in header { html += "<th>\(Page.escape(cell))</th>" }
        html += "</tr></thead><tbody>"
        for (number, row) in parsed.rows.dropFirst().enumerated() {
            html += "<tr><td class=\"n\">\(number + 1)</td>"
            for cell in row { html += "<td>\(Page.escape(cell))</td>" }
            html += "</tr>"
        }
        return Page.wrap(html + "</tbody></table>")
    }
}
