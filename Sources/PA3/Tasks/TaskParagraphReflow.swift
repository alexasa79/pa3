import Foundation

enum TaskParagraphReflow {
    static let rulers = [80, 100, 120]

    struct Edit {
        let range: NSRange
        let text: String
        let cursor: Int
        let width: Int
    }

    private static let prefix = try! NSRegularExpression(
        pattern: #"^([ \t]*(?:>[ \t]*)*)(?:(?:[-+*]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?"#
    )
    private static let words = try! NSRegularExpression(pattern: #"\S+"#)
    private static let setext = try! NSRegularExpression(pattern: #"^ {0,3}(?:=+|-+)[ \t]*$"#)

    private struct Line {
        let range: NSRange
        let base: String
        let marker: String
        let quoteDepth: Int
        let hardBreak: String
        var barrier: Bool

        var prefixLength: Int { base.utf16.count + marker.utf16.count }
    }

    private static func columns(_ text: String, startingAt start: Int = 0) -> Int {
        text.reduce(start) { column, character in
            character == "\t" ? column + 4 - column % 4 : column + 1
        }
    }

    static func edit(in text: String, at cursor: Int) -> Edit? {
        let source = text as NSString
        guard source.length > 0, cursor <= source.length else { return nil }
        if cursor == source.length, source.lineRange(for: NSRange(location: cursor, length: 0)).length == 0 {
            return nil
        }

        var blocks: Set<Int> = []
        var inline: [NSRange] = []
        for token in TaskMarkdownHighlighter.tokens(in: text, highlightTaskTags: false) {
            switch token.kind {
            case .codeFence, .codeBlock, .heading, .horizontalRule, .tableBorder:
                blocks.insert(source.lineRange(for: NSRange(location: token.range.location, length: 0)).location)
            case .inlineCode, .linkText, .linkURL, .image:
                inline.append(token.range)
            default: break
            }
        }
        inline.sort { $0.location < $1.location }

        var lines: [Line] = []
        var current = 0
        var offset = 0
        while offset < source.length {
            var end = 0
            var contentEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let range = NSRange(location: offset, length: contentEnd - offset)
            let raw = source.substring(with: range)
            let match = prefix.firstMatch(in: raw, range: NSRange(location: 0, length: range.length))!
            let base = (raw as NSString).substring(with: match.range(at: 1))
            let markerRange = NSRange(location: match.range(at: 1).length,
                                      length: match.range.length - match.range(at: 1).length)
            let marker = (raw as NSString).substring(with: markerRange)
            let content = (raw as NSString).substring(from: match.range.length)
            let trailingSlashes = content.reversed().prefix { $0 == "\\" }.count
            let hardBreak = trailingSlashes % 2 == 1 ? "\\" : String(content.reversed().prefix { $0 == " " })
            let underline = setext.firstMatch(in: raw, range: NSRange(location: 0, length: range.length)) != nil
            if underline, let previous = lines.indices.last, lines[previous].marker.isEmpty {
                lines[previous].barrier = true
            }
            if cursor >= offset && (cursor < end || cursor == source.length && end == cursor) {
                current = lines.count
            }
            lines.append(Line(range: range, base: base, marker: marker, quoteDepth: base.filter { $0 == ">" }.count,
                              hardBreak: hardBreak == "\\" || hardBreak.count >= 2 ? hardBreak : "",
                              barrier: blocks.contains(offset) || underline || content.isEmpty))
            offset = end
        }

        guard !lines[current].barrier else { return nil }
        func joins(_ first: Line, _ second: Line) -> Bool {
            !first.barrier && !second.barrier && first.hardBreak.isEmpty
                && first.quoteDepth == second.quoteDepth && second.marker.isEmpty
        }
        var first = current
        var last = current
        while first > 0, joins(lines[first - 1], lines[first]) { first -= 1 }
        while last + 1 < lines.count, joins(lines[last], lines[last + 1]) { last += 1 }

        let paragraph = lines[first...last]
        let opening = lines[first]
        // Four columns of initial indentation form a Markdown code block.
        guard opening.quoteDepth > 0 || !opening.marker.isEmpty || columns(opening.base) < 4 else { return nil }
        let extent = paragraph.map { columns(source.substring(with: $0.range)) }.max() ?? 0
        let firstRuler = rulers.firstIndex { $0 > extent } ?? 0
        let firstPrefix = opening.base + opening.marker
        let continuation = opening.base + String(repeating: " ", count: columns(firstPrefix) - columns(opening.base))
        let separator = first < last
            ? source.substring(with: NSRange(location: NSMaxRange(opening.range),
                                              length: lines[first + 1].range.location - NSMaxRange(opening.range)))
            : newline(near: lines[last].range, in: source)

        let range = NSUnionRange(opening.range, lines[last].range)
        func wrap(to width: Int) -> Edit? {
            var result = firstPrefix
            var lineWidth = columns(result)
            var hasWord = false
            var newCursor: Int?
            var outputOffset = result.utf16.count
            var spanIndex = 0
            for line in paragraph {
                let escapedBreak = line.hardBreak == "\\" ? 1 : 0
                let content = NSRange(location: line.range.location + line.prefixLength,
                                      length: line.range.length - line.prefixLength - escapedBreak)
                var ranges: [NSRange] = []
                for match in words.matches(in: text, range: content) {
                    let word = match.range
                    while spanIndex < inline.count, NSMaxRange(inline[spanIndex]) <= word.location { spanIndex += 1 }
                    if let previous = ranges.last, spanIndex < inline.count,
                       inline[spanIndex].location < word.location,
                       NSMaxRange(previous) > inline[spanIndex].location {
                        ranges[ranges.count - 1] = NSUnionRange(previous, word)
                    } else {
                        ranges.append(word)
                    }
                }
                for range in ranges {
                    let word = source.substring(with: range)
                    if hasWord {
                        let join: String
                        if columns(word, startingAt: lineWidth + 1) > width {
                            join = separator + continuation
                            lineWidth = columns(continuation)
                        } else {
                            join = " "
                            lineWidth += 1
                        }
                        result += join
                        outputOffset += join.utf16.count
                    }
                    if newCursor == nil, cursor < NSMaxRange(range) {
                        newCursor = outputOffset + max(0, cursor - range.location)
                    }
                    result += word
                    outputOffset += range.length
                    lineWidth = columns(word, startingAt: lineWidth)
                    hasWord = true
                }
            }
            guard hasWord else { return nil }
            result += lines[last].hardBreak
            return Edit(range: range, text: result,
                        cursor: opening.range.location + (newCursor ?? outputOffset), width: width)
        }

        let original = source.substring(with: range)
        for offset in rulers.indices {
            let width = rulers[(firstRuler + offset) % rulers.count]
            guard let edit = wrap(to: width) else { return nil }
            if edit.text != original { return edit }
        }
        return nil
    }

    private static func newline(near range: NSRange, in source: NSString) -> String {
        let end = NSMaxRange(range)
        if end < source.length {
            return source.substring(with: NSRange(location: end, length: NSMaxRange(source.lineRange(for: range)) - end))
        }
        if range.location > 0 {
            let previous = source.character(at: range.location - 1)
            if previous == 13 { return "\r" }
            if previous == 10, range.location > 1, source.character(at: range.location - 2) == 13 { return "\r\n" }
        }
        return "\n"
    }
}
