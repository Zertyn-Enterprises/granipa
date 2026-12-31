import SwiftUI

enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case bullet(indent: Int, text: String)
    case numbered(indent: Int, marker: String, text: String)
    case paragraph(String)
}

enum MarkdownParser {
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        for rawLine in markdown.components(separatedBy: .newlines) {
            if let block = block(from: rawLine) {
                blocks.append(block)
            }
        }
        return blocks
    }

    /// Walks physical lines until `maxBlocks` non-empty blocks. Does not split
    /// the unread tail. `linesVisited` includes skipped blanks.
    static func parse(
        _ markdown: String, maxBlocks: Int
    ) -> (blocks: [MarkdownBlock], linesVisited: Int) {
        var blocks: [MarkdownBlock] = []
        var linesVisited = 0
        guard maxBlocks > 0 else { return ([], 0) }
        var start = markdown.startIndex
        let end = markdown.endIndex
        while start < end, blocks.count < maxBlocks {
            var lineEnd = start
            while lineEnd < end, !markdown[lineEnd].isNewline {
                markdown.formIndex(after: &lineEnd)
            }
            linesVisited += 1
            if let parsed = block(from: markdown[start..<lineEnd]) {
                blocks.append(parsed)
            }
            if lineEnd == end { break }
            start = markdown.index(after: lineEnd)
        }
        return (blocks, linesVisited)
    }

    static func checked(_ text: String) -> Bool? {
        if text.hasPrefix("[ ] ") { return false }
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return true }
        return nil
    }

    /// Edit only the marker. Preserve original indentation, bullet style and line endings.
    static func toggleChecklist(at index: Int, in markdown: inout String) {
        var blockIndex = 0
        for line in markdown.split(whereSeparator: \.isNewline) {
            guard let item = block(from: line) else { continue }
            if index == blockIndex {
                guard case .bullet(_, let text) = item, let checked = checked(text),
                      let opening = line.firstIndex(of: "[") else { return }
                let marker = line.index(after: opening)
                markdown.replaceSubrange(marker...marker, with: checked ? " " : "x")
                return
            }
            blockIndex += 1
        }
    }

    private static func block<S: StringProtocol>(from rawLine: S) -> MarkdownBlock? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        let leading = rawLine.prefix { $0 == " " || $0 == "\t" }
        let indentWidth = leading.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let indent = min(indentWidth / 2, 4)

        if trimmed.hasPrefix("#") {
            let hashes = trimmed.prefix(while: { $0 == "#" })
            let rest = trimmed.dropFirst(hashes.count)
            if hashes.count <= 6, rest.hasPrefix(" ") {
                let text = rest.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    return .heading(level: hashes.count, text: text)
                }
            }
        }
        if let text = bulletText(of: trimmed) {
            return .bullet(indent: indent, text: text)
        }
        if let (marker, text) = numberedText(of: trimmed) {
            return .numbered(indent: indent, marker: marker, text: text)
        }
        return .paragraph(trimmed)
    }

    private static func bulletText(of line: String) -> String? {
        for prefix in ["- ", "* ", "• "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func numberedText(of line: String) -> (String, String)? {
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return ("\(digits).", String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
    }
}

/// Bounded cache for parsed inline markdown `AttributedString`s so toggling an
/// action item or disclosure does not re-parse every visible block.
@MainActor
enum InlineMarkdownCache {
    private final class Box {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 512
        return c
    }()

    static func text(for markdown: String) -> Text {
        // Plain text without markdown syntax tokens needs no Foundation parse.
        if !markdown.contains(where: { $0 == "*" || $0 == "_" || $0 == "`" || $0 == "[" || $0 == "~" || $0 == "\\" }) {
            return Text(markdown)
        }
        let key = markdown as NSString
        if let cached = cache.object(forKey: key) {
            return Text(cached.attributed)
        }
        if var attributed = try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        {
            if markdown.contains(CitationParser.urlScheme) {
                for run in attributed.runs {
                    guard let link = run.link, link.scheme == CitationParser.urlScheme else { continue }
                    let range = run.range
                    attributed[range].foregroundColor = Theme.accentLight
                    attributed[range].font = .system(size: 12, weight: .medium).monospacedDigit()
                    attributed[range].backgroundColor = Theme.accent.opacity(0.12)
                }
            }
            cache.setObject(Box(attributed), forKey: key)
            return Text(attributed)
        }
        return Text(markdown)
    }
}

/// Renders pre-parsed blocks. The parse belongs to `EnhancedNotesDocument`,
/// so body evaluation never touches the raw markdown, and the lazy stack
/// only instantiates rows as they approach the viewport.
struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    var toggleChecklist: ((Int) -> Void)?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 11) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index], index: index)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, index: Int) -> some View {
        switch block {
        case .heading(let level, let text):
            VStack(alignment: .leading, spacing: 6) {
                InlineMarkdownCache.text(for: text)
                    .font(headingFont(level))
                    .foregroundStyle(Theme.textPrimary)
                if level <= 2 {
                    Rectangle()
                        .fill(Theme.borderSubtle)
                        .frame(height: 1)
                }
            }
            .padding(.top, level <= 2 ? 16 : 10)
        case .bullet(let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                let checked = MarkdownParser.checked(text)
                if let checked {
                    let marker = Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? Theme.accentLight : Theme.textSecondary)
                    if let toggleChecklist {
                        Button { toggleChecklist(index) } label: { marker }
                            .buttonStyle(.plain)
                            .accessibilityLabel(checked ? "Uncheck item" : "Check item")
                    } else { marker }
                } else {
                    Text(indent == 0 ? "•" : "◦")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textTertiary)
                }
                InlineMarkdownCache.text(for: checked == nil ? text : String(text.dropFirst(4)))
                    .font(.system(size: 14))
                    .strikethrough(checked == true)
                    .lineSpacing(5)
                    .foregroundStyle(checked == true ? Theme.textSecondary : Theme.textPrimary.opacity(0.9))
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .numbered(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(marker)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                InlineMarkdownCache.text(for: text)
                    .font(.system(size: 14))
                    .lineSpacing(5)
                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .paragraph(let text):
            InlineMarkdownCache.text(for: text)
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundStyle(Theme.textPrimary.opacity(0.9))
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 19, weight: .semibold)
        case 2: return .system(size: 16.5, weight: .semibold)
        default: return .system(size: 14.5, weight: .semibold)
        }
    }
}
