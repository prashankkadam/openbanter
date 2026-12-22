import AppKit
import SwiftUI

/// Read-only code display with line numbers, colors, breakpoints in the margin,
/// a marked line, and the line the debugger is paused on.
struct CodeView: NSViewRepresentable {
    let file: OpenFile
    var showLineNumbers = true
    var breakpoints: Set<Int> = []
    var executionLine: Int?
    var onToggleBreakpoint: ((Int) -> Void)?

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
        let state = context.coordinator
        let ruler = scroll.verticalRulerView as? LineNumberRuler
        ruler?.onToggle = onToggleBreakpoint

        let contentChanged = state.text != file.text || state.path != file.path
        if contentChanged {
            let samePath = state.path == file.path
            let position = text.visibleRect.origin
            state.text = file.text
            state.path = file.path
            text.textStorage?.setAttributedString(Highlighter.highlight(file.text, language: file.language))
            // Reloading the same file (after an edit) keeps your place.
            text.scroll(samePath ? position : .zero)
        }
        let marksChanged = contentChanged || state.line != file.line || state.executionLine != executionLine
        if marksChanged {
            let moved = state.executionLine != executionLine ? executionLine : (state.line != file.line || contentChanged ? file.line : nil)
            state.line = file.line
            state.executionLine = executionLine
            CodeView.mark(text, jumpLine: file.line, executionLine: executionLine)
            if let target = moved ?? (contentChanged ? (executionLine ?? file.line) : nil) {
                DispatchQueue.main.async { CodeView.scroll(text, toLine: target) }
            }
        }
        if ruler?.breakpoints != breakpoints || ruler?.executionLine != executionLine || marksChanged {
            ruler?.breakpoints = breakpoints
            ruler?.executionLine = executionLine
            ruler?.markedLine = file.line
            ruler?.needsDisplay = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var text: String?
        var path: String?
        var line: Int?
        var executionLine: Int?
    }

    static func range(ofLine line: Int, in string: NSString) -> NSRange? {
        guard line >= 1 else { return nil }
        var current = 1
        var location = 0
        while current < line {
            guard location < string.length else { return nil }
            location = NSMaxRange(string.lineRange(for: NSRange(location: location, length: 0)))
            current += 1
        }
        guard location <= string.length else { return nil }
        return string.lineRange(for: NSRange(location: location, length: 0))
    }

    /// Paints the jumped-to line and the paused line. Painted on the layout, not the text, so it is easy to move.
    private static func mark(_ text: NSTextView, jumpLine: Int?, executionLine: Int?) {
        guard let layout = text.layoutManager else { return }
        let string = text.string as NSString
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: string.length))
        if let jumpLine, jumpLine != executionLine, let range = range(ofLine: jumpLine, in: string) {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.22), forCharacterRange: range)
        }
        if let executionLine, let range = range(ofLine: executionLine, in: string) {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.30), forCharacterRange: range)
        }
    }

    private static func scroll(_ text: NSTextView, toLine line: Int) {
        guard let container = text.textContainer, let layout = text.layoutManager,
              let range = range(ofLine: line, in: text.string as NSString)
        else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        // Already comfortably on screen: do not move, so stepping does not make the code jump around.
        let visible = text.visibleRect.insetBy(dx: 0, dy: 40)
        if rect.minY >= visible.minY && rect.maxY <= visible.maxY { return }
        rect.origin.x = text.visibleRect.origin.x
        rect.origin.y = max(0, rect.origin.y - text.visibleRect.height / 3)
        rect.size.width = 1
        rect.size.height = text.visibleRect.height
        text.scrollToVisible(rect)
    }
}

/// The strip to the left of the code: line numbers, breakpoint dots, and the paused-line arrow.
/// Click a line number to add or remove a breakpoint.
final class LineNumberRuler: NSRulerView {
    weak var textView: NSTextView?
    var markedLine: Int?
    var executionLine: Int?
    var breakpoints: Set<Int> = []
    var onToggle: ((Int) -> Void)?

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 54
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSText.didChangeNotification, object: textView)
        scrollView.contentView.postsBoundsChangedNotifications = true
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func refresh() { needsDisplay = true }

    private func lineNumber(atCharacter index: Int, in string: NSString) -> Int {
        var line = 1
        var location = 0
        while location < index {
            let end = NSMaxRange(string.lineRange(for: NSRange(location: location, length: 0)))
            if end > index || end == location { break }
            location = end
            line += 1
        }
        return line
    }

    override func mouseDown(with event: NSEvent) {
        guard let onToggle, let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let point = convert(event.locationInWindow, from: nil)
        let y = point.y + textView.visibleRect.minY - textView.textContainerInset.height
        guard layout.numberOfGlyphs > 0, y >= 0 else { return }
        let glyph = layout.glyphIndex(for: NSPoint(x: 1, y: y), in: container)
        let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard y <= fragment.maxY else { return }
        let character = layout.characterIndexForGlyph(at: glyph)
        onToggle(lineNumber(atCharacter: character, in: textView.string as NSString))
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer,
              layout.numberOfGlyphs > 0
        else { return }
        let string = textView.string as NSString
        let visible = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let firstCharacter = layout.characterIndexForGlyph(at: visible.location)
        var line = lineNumber(atCharacter: firstCharacter, in: string)

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let inset = textView.textContainerInset.height
        var character = string.lineRange(for: NSRange(location: firstCharacter, length: 0)).location
        let lastCharacter = NSMaxRange(layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil))

        while character <= lastCharacter && character < string.length {
            let lineRange = string.lineRange(for: NSRange(location: character, length: 0))
            let glyph = layout.glyphIndexForCharacter(at: lineRange.location)
            let used = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = used.minY + inset - textView.visibleRect.minY

            if breakpoints.contains(line) {
                let size: CGFloat = 10
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: y + (used.height - size) / 2, width: size, height: size)).fill()
            }
            if line == executionLine {
                let arrow = NSBezierPath()
                let middle = y + used.height / 2
                arrow.move(to: NSPoint(x: 17, y: middle - 5))
                arrow.line(to: NSPoint(x: 24, y: middle))
                arrow.line(to: NSPoint(x: 17, y: middle + 5))
                arrow.close()
                NSColor.systemGreen.setFill()
                arrow.fill()
            }

            let strong = line == markedLine || line == executionLine
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: strong ? NSColor.labelColor : NSColor.tertiaryLabelColor,
            ]
            let label = "\(line)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: y + (used.height - size.height) / 2), withAttributes: attributes)

            line += 1
            let next = NSMaxRange(lineRange)
            if next <= character { break }
            character = next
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
