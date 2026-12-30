import Foundation

/// A single replacement plus the inclusive selection endpoints in the resulting text.
struct TaskVisualEdit {
    let range: NSRange
    let text: String
    let anchor: Int
    let head: Int

    static func moveLines(in source: NSString, anchor: Int, head: Int, down: Bool) -> Self? {
        let first = TaskEditorText.line(source, at: min(anchor, head))
        let last = TaskEditorText.line(source, at: max(anchor, head))
        let start = first.range.location
        let end = last.contentEnd
        // The implicit empty row after a terminal newline isn't a line to swap.
        guard last.range.length > 0 else { return nil }
        let adjacent: TaskEditorText.Line
        if down {
            let next = NSMaxRange(last.range)
            guard next < source.length else { return nil }
            adjacent = TaskEditorText.line(source, at: next)
        } else {
            guard start > 0 else { return nil }
            adjacent = TaskEditorText.line(source, at: start - 1)
        }
        // Swap the two bodies around the existing separator, including CRLF.
        let block = NSRange(start..<end)
        let neighbor = NSRange(adjacent.range.location..<adjacent.contentEnd)
        let (left, right) = down ? (block, neighbor) : (neighbor, block)
        let split = source.substring(with: NSRange(left.upperBound..<right.location))
        let swapped = source.substring(with: right) + split + source.substring(with: left)
        let delta = down ? right.upperBound - end : left.location - start
        return Self(range: NSRange(left.location..<right.upperBound), text: swapped,
                    anchor: anchor + delta, head: head + delta)
    }

    static func toggleComments(in text: String, anchor: Int, head: Int) -> Self? {
        let source = text as NSString
        let start = TaskEditorText.line(source, at: min(anchor, head)).range.location
        let end = TaskEditorText.line(source, at: max(anchor, head)).contentEnd
        let range = NSRange(location: start, length: end - start)
        guard let prefix = TaskMarkdownHighlighter.lineCommentPrefix(in: text, for: range) else { return nil }
        var result = ""
        var cursor = start
        var newAnchor = anchor
        var newHead = head
        while cursor <= end {
            let line = TaskEditorText.line(source, at: cursor)
            var point = cursor
            while point < line.contentEnd && [9, 32].contains(source.character(at: point)) { point += 1 }
            let body = source.substring(with: NSRange(location: point, length: line.contentEnd - point))
            let insert = prefix + " "
            let remove = body.hasPrefix(insert) ? insert.utf16.count : (body.hasPrefix(prefix) ? prefix.utf16.count : 0)
            let delta = remove > 0 ? -remove : insert.utf16.count
            func adjusted(_ position: Int) -> Int {
                let shift = result.utf16.count - (cursor - start)
                return shift + (position < point ? position : max(point, position + delta))
            }
            if (cursor...line.contentEnd).contains(anchor) { newAnchor = adjusted(anchor) }
            if (cursor...line.contentEnd).contains(head) { newHead = adjusted(head) }
            result += source.substring(with: NSRange(location: cursor, length: point - cursor))
            if remove == 0 { result += insert }
            let next = min(end, NSMaxRange(line.range))
            result += source.substring(with: NSRange(location: point + remove, length: next - point - remove))
            if line.contentEnd == end { break }
            cursor = next
        }
        return Self(range: range, text: result, anchor: newAnchor, head: newHead)
    }
}
