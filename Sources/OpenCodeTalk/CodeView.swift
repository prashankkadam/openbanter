import AppKit
import SwiftUI

/// Read-only code display with line numbers, colors, and an optional marked line.
struct CodeView: NSViewRepresentable {
    let file: OpenFile
    var showLineNumbers = true

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.drawsBackground = true
        text.backgroundColor = .textBackgroundColor
        text.textContainerInset = NSSize(width: 6, height: 8)
        // Long lines scroll sideways instead of wrapping, like an editor.
        text.isHorizontallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if showLineNumbers {
            let ruler = LineNumberRuler(textView: text, scrollView: scroll)
            scroll.verticalRulerView = ruler
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        if context.coordinator.shown != file {
            let contentChanged = context.coordinator.shown?.text != file.text || context.coordinator.shown?.path != file.path
            context.coordinator.shown = file
            if contentChanged {
                text.textStorage?.setAttributedString(Highlighter.highlight(file.text, language: file.language))
                text.scroll(.zero)
            }
            (scroll.verticalRulerView as? LineNumberRuler)?.markedLine = file.line
            if let line = file.line {
                DispatchQueue.main.async { CodeView.reveal(line: line, in: text) }
            }
            scroll.verticalRulerView?.needsDisplay = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: OpenFile?
    }

    private static func reveal(line: Int, in text: NSTextView) {
        let string = text.string as NSString
        var current = 1
        var location = 0
        while current < line, location < string.length {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            current += 1
        }
        guard location <= string.length else { return }
        let range = string.lineRange(for: NSRange(location: min(location, max(0, string.length - 1)), length: 0))
        text.textStorage?.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.28), range: range)
        text.scrollRangeToVisible(range)
        if let container = text.textContainer, let layout = text.layoutManager {
            // Put the line near the middle rather than at the very edge.
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.y = max(0, rect.origin.y - text.visibleRect.height / 3)
            rect.size.height = text.visibleRect.height
            text.scrollToVisible(rect)
        }
    }
}

/// The strip of line numbers to the left of the code.
final class LineNumberRuler: NSRulerView {
    weak var textView: NSTextView?
    var markedLine: Int?

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 46
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSText.didChangeNotification, object: textView)
        scrollView.contentView.postsBoundsChangedNotifications = true
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func refresh() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let string = textView.string as NSString
        let visible = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let firstCharacter = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil).location

        // Count the lines above the first visible one.
        var line = 1
        var index = 0
        while index < firstCharacter {
            let range = string.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(range)
            line += 1
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let inset = textView.textContainerInset.height
        var glyph = visible.location
        let end = NSMaxRange(visible)
        while glyph <= end {
            let character = layout.characterIndexForGlyph(at: min(glyph, max(0, layout.numberOfGlyphs - 1)))
            let lineRange = string.lineRange(for: NSRange(location: min(character, string.length), length: 0))
            let glyphs = layout.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
            var used = layout.lineFragmentRect(forGlyphAt: min(glyphs.location, max(0, layout.numberOfGlyphs - 1)), effectiveRange: nil)
            if layout.numberOfGlyphs == 0 { used = .zero }
            let y = used.minY + inset - textView.visibleRect.minY
            let marked = line == markedLine
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: marked ? NSColor.labelColor : NSColor.tertiaryLabelColor,
            ]
            let label = "\(line)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (used.height - size.height) / 2), withAttributes: attributes)
            line += 1
            let next = NSMaxRange(glyphs)
            if next <= glyph { break }
            glyph = next
            if lineRange.length == 0 { break }
        }
    }
}

/// Simple, fast coloring: comments, strings, numbers and keywords. Not a full parser.
enum Highlighter {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private static let keywords: [String: Set<String>] = [
        "py": ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "import", "from", "as",
               "with", "try", "except", "finally", "raise", "lambda", "yield", "pass", "break", "continue", "None", "True",
               "False", "self", "async", "await", "global", "nonlocal", "assert", "del", "is"],
        "swift": ["func", "let", "var", "class", "struct", "enum", "protocol", "extension", "return", "if", "else", "guard", "for",
                  "while", "in", "switch", "case", "default", "import", "private", "public", "static", "final", "init", "self",
                  "nil", "true", "false", "try", "catch", "throw", "throws", "async", "await", "some", "any", "where"],
        "js": ["function", "const", "let", "var", "class", "return", "if", "else", "for", "while", "in", "of", "switch", "case",
               "default", "import", "export", "from", "new", "this", "null", "undefined", "true", "false", "try", "catch",
               "throw", "async", "await", "typeof", "interface", "type", "extends", "implements", "public", "private"],
        "sh": ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac", "function", "return",
               "export", "local", "set", "echo", "exit"],
        "c": ["int", "float", "double", "char", "void", "struct", "class", "return", "if", "else", "for", "while", "switch",
              "case", "default", "const", "static", "include", "define", "template", "typename", "namespace", "using",
              "public", "private", "new", "delete", "nullptr", "true", "false", "auto", "fn", "let", "mut", "impl", "pub",
              "use", "match", "func", "package", "go", "defer", "type", "interface", "var"],
    ]

    private static func family(_ language: String) -> String {
        switch language {
        case "py", "pyi", "ipynb": return "py"
        case "swift": return "swift"
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "json": return "js"
        case "sh", "bash", "zsh", "yaml", "yml", "toml", "cfg", "ini", "properties", "dockerfile", "tf": return "sh"
        case "c", "h", "cc", "cpp", "hpp", "java", "kt", "rs", "go", "cs", "m", "mm", "scala": return "c"
        default: return ""
        }
    }

    static func highlight(_ text: String, language: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let whole = NSRange(location: 0, length: (text as NSString).length)
        if language == "diff" {
            colorDiff(result, text: text)
            return result
        }
        let family = family(language)
        // Very large files stay plain so opening them is instant.
        guard !family.isEmpty, whole.length < 600_000 else { return result }

        func apply(_ pattern: String, _ color: NSColor, options: NSRegularExpression.Options = []) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            regex.enumerateMatches(in: text, range: whole) { match, _, _ in
                if let range = match?.range { result.addAttribute(.foregroundColor, value: color, range: range) }
            }
        }

        if let words = keywords[family] {
            apply("\\b(" + words.sorted().joined(separator: "|") + ")\\b", .systemPink)
        }
        apply("\\b\\d+(\\.\\d+)?([eE][+-]?\\d+)?\\b", .systemOrange)
        if family == "py" {
            apply("(?m)^\\s*@\\w[\\w.]*", .systemTeal)
            apply("(?<=\\bdef\\s)\\w+|(?<=\\bclass\\s)\\w+", .systemBlue)
        }
        // Strings and comments last, so they override keywords found inside them.
        apply("\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'", .systemGreen)
        if family == "py" {
            apply("\"\"\"[\\s\\S]*?\"\"\"|'''[\\s\\S]*?'''", .systemGreen)
        }
        switch family {
        case "py", "sh":
            apply("(?m)(?<![\\w'\"])#.*$", .secondaryLabelColor)
        default:
            apply("(?m)//.*$", .secondaryLabelColor)
            apply("/\\*[\\s\\S]*?\\*/", .secondaryLabelColor)
        }
        return result
    }

    private static func colorDiff(_ result: NSMutableAttributedString, text: String) {
        let string = text as NSString
        var location = 0
        while location < string.length {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            let line = string.substring(with: range)
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                result.addAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.18), range: range)
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                result.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.18), range: range)
            } else if line.hasPrefix("@@") {
                result.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: range)
            } else if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("+++") || line.hasPrefix("---") {
                result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            }
            location = NSMaxRange(range)
        }
    }
}
