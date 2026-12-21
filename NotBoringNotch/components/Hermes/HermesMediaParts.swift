import Foundation

/// Split delivery markers from chat text before the bubble applies its own Markdown styling.
/// Keep the parts in message order, including media between two paragraphs.
enum HermesMediaParts: Equatable {
    case text(String)
    case image(String)
    case audio(String)
    case file(String)

    var isImage: Bool { if case .image = self { true } else { false } }

    /// Images need an independent background so a transparent attachment
    /// never removes the fill underneath its caption.
    static func bubbles(_ parts: [Self]) -> [[Self]] {
        TelegramBubbleGrouping.separate(parts, image: \.isImage) { part in
            switch part {
            case .audio, .image: true
            case .text, .file: false
            }
        }
    }

    static func attachment(_ path: String, image: Bool = false) -> Self {
        if image { return .image(path) }
        let ext = webURL(path)?.pathExtension ?? (path as NSString).pathExtension
        switch ext.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff", "avif":
            return .image(path)
        case "m4a", "mp3", "wav", "aac", "aiff", "aif", "aifc", "flac", "caf", "ogg", "oga", "opus":
            return .audio(path)
        default:
            return .file(path)
        }
    }

    static func webURL(_ path: String) -> URL? {
        guard let url = URL(string: path), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    private static let markdown = try? NSRegularExpression(
        pattern: #"(?<!\\)!\[[^\]\n]*\]\(\s*(<[^>]+>|(?:[^\s()]|\([^()]*\))+)(?:\s+\"[^\"]*\")?\s*\)"#)

    /// Hold literal code aside while both HermesKit and Notch look for deliveries.
    /// An inline example can contain a full image, a voice path or a MEDIA: line.
    static func reply(_ message: String, outgoing: Bool = false, prepare: (String) -> String = { $0 }) -> [Self] {
        func deliveries(_ source: String) -> [Self] {
            let body = prepare(source)
            guard !body.isEmpty else { return [] }
            return outgoing ? [.text(body)] : extract(body)
        }
        let source = message.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard source.contains("`") || source.contains("~~~") || source.contains("    ") || source.contains("\t")
        else { return deliveries(source) }
        let hasCandidate = source.contains("MEDIA:") || source.contains("![") || source.contains("[[")
            || source.contains("@image:") || source.contains("@file:") || source.contains("[Image attached at:")
            || source.contains("tts_") || source.contains("fish-")
            || source.range(of: #"(?m)^[ \t]*[\x22']?~?/(?!/)"#, options: .regularExpression) != nil
        guard hasCandidate,
              let parsed = try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true))
        else { return deliveries(source) }

        // Foundation's source positions keep quoted, indented and variable-length fences
        // consistent with the renderer. An indented block can end at column zero.
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        let marker = source.contains("\u{FFFC}") ? UUID().uuidString : "\u{FFFC}"
        var originals: [String] = []
        var masked = ""
        var cursor = source.startIndex
        for run in parsed.runs {
            guard let position = run.markdownSourcePosition,
                  lines.indices.contains(position.startLine - 1),
                  lines.indices.contains(position.endLine - 1) else { continue }
            let line = lines[position.startLine - 1]
            let range: Range<String.Index>
            if case .codeBlock = run.presentationIntent?.components.first?.kind {
                let last = max(position.startLine, position.endLine - (position.endColumn == 0 ? 1 : 0))
                range = line.startIndex..<lines[last - 1].endIndex
            } else if run.inlinePresentationIntent?.contains(.code) == true,
                      let span = Range(position, in: source) {
                // Delivery directives explicitly accept a path wrapped in backticks.
                let prefix = line.drop(while: \.isWhitespace)
                if prefix.hasPrefix("MEDIA:") || prefix.hasPrefix("@image:") || prefix.hasPrefix("@file:") { continue }
                range = span
            } else {
                continue
            }
            guard range.lowerBound >= cursor else { continue }
            masked += source[cursor..<range.lowerBound]
            masked += marker + String(originals.count) + marker
            originals.append(String(source[range]))
            cursor = range.upperBound
        }
        guard !originals.isEmpty else { return deliveries(source) }
        masked += source[cursor...]
        return deliveries(masked).map { part in
            guard case .text(let words) = part, words.contains(marker) else { return part }
            // A speech service can remove a whole label, including its code.
            // Number the slots so any following examples still stay in place.
            let pieces = words.components(separatedBy: marker).enumerated().map { offset, piece in
                guard !offset.isMultiple(of: 2), let index = Int(piece), originals.indices.contains(index) else { return piece }
                return originals[index]
            }
            return .text(pieces.joined())
        }
    }

    private static func extract(_ message: String) -> [Self] {
        guard message.contains("MEDIA:") || message.contains("![") || message.contains("[[")
                || message.contains("/") else { return [.text(message)] }
        var parts: [Self] = []
        var pending: [String] = []
        func flush() {
            let words = pending.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !words.allSatisfy(\.isWhitespace) { parts.append(.text(words)) }
            pending.removeAll(keepingCapacity: true)
        }
        for line in message.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[[audio_as_voice]]" || trimmed == "[[as_document]]" { continue }
            let explicit = trimmed.hasPrefix("MEDIA:")
            let path = unquoted(explicit ? String(trimmed.dropFirst(6)) : trimmed)
            if !path.isEmpty && (explicit || isStandaloneFile(path, line: trimmed)) {
                flush()
                parts.append(attachment(path))
                continue
            }
            guard line.contains("!["), let markdown else {
                pending.append(line)
                continue
            }
            var start = line.startIndex
            for match in markdown.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let token = Range(match.range, in: line), let target = Range(match.range(at: 1), in: line)
                else { continue }
                let raw = String(line[target]).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                guard let url = URL(string: raw), (url.scheme == nil && url.host == nil) || url.isFileURL ||
                    webURL(raw) != nil else { continue }
                var words = line[start..<token.lowerBound]
                while words.last?.isWhitespace == true { words.removeLast() }
                pending.append(String(words))
                flush()
                parts.append(.image(webURL(raw) == nil ? url.path : raw))
                start = line[token.upperBound...].drop(while: \.isWhitespace).startIndex
            }
            pending.append(String(line[start...]))
        }
        flush()
        return parts.isEmpty ? [.text(message)] : parts
    }

    private static func unquoted(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespaces)
        if let quote = path.first, "`\"'".contains(quote), path.count > 1, path.last == quote {
            return String(path.dropFirst().dropLast())
        }
        return path
    }

    private static func isStandaloneFile(_ path: String, line: String) -> Bool {
        guard !line.contains("`"), !path.hasPrefix("//"), path.hasPrefix("/") || path.hasPrefix("~/") else { return false }
        // Keep slash commands like "/btw inspect /tmp/photo.png" as text. Explicitly
        // quoted filenames and paths such as "/tmp/my photo.png" can contain spaces.
        if path == line, let space = path.firstIndex(where: \.isWhitespace),
           !path[..<space].dropFirst().contains("/") { return false }
        if case .file = attachment(path) { return false }
        return true
    }
}


/// Each run of images owns a surface. Voice notes stay independent and
/// captions never inherit the transparency of a neighbouring sticker.
enum TelegramBubbleGrouping {
    static func separate<Part>(_ parts: [Part], image: (Part) -> Bool,
                               when separate: (Part) -> Bool) -> [[Part]] {
        var groups: [[Part]] = []
        for part in parts {
            if let previous = groups.last?.last,
               image(part) ? image(previous) : !separate(part) && !separate(previous) {
                groups[groups.count - 1].append(part)
            } else {
                groups.append([part])
            }
        }
        return groups
    }
}

/// Reserve tile frames before any bytes arrive. Neither download order nor
/// a failed image changes the row height or the reading position.
enum ChatAlbumLayout {
    static func frames(count: Int, width: CGFloat) -> [CGRect] {
        guard count > 0, width > 12 else { return [] }
        let gap: CGFloat = 3
        let height = min(380, width * (count <= 2 ? 0.5 : count <= 6 ? 0.74 : 0.96))
        if count == 3 {
            let side = (height - gap) / 2
            return [CGRect(x: 0, y: 0, width: width - side - gap, height: height),
                    CGRect(x: width - side, y: 0, width: side, height: side),
                    CGRect(x: width - side, y: side + gap, width: side, height: side)]
        }
        let rows = count <= 2 ? 1 : count <= 6 ? 2 : 3
        let rowHeight = (height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        return (0..<rows).flatMap { row -> [CGRect] in
            let columns = count / rows + (row < count % rows ? 1 : 0)
            let w = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            return (0..<columns).map { column in
                CGRect(x: CGFloat(column) * (w + gap), y: CGFloat(row) * (rowHeight + gap),
                       width: w, height: rowHeight)
            }
        }
    }
}

/// A presentation-only index. Keep original messages for per-tile actions,
/// and keep the first row ID stable as another photo joins the batch.
struct ChatPhotoRuns<Row: Identifiable> {
    struct Stamp: Equatable {
        let sender: String
        let turn: String?
        let date: Date
    }
    private(set) var rows: [Row] = []
    private(set) var albums: [Row.ID: [Row]] = [:]

    init(_ input: [Row], stamp: (Row) -> Stamp?) {
        var first: Stamp?
        var last: Date?
        rows.reserveCapacity(input.count)
        for row in input {
            let current = stamp(row)
            if let start = first, let current, let last, let head = rows.last,
               start.sender == current.sender, start.turn == current.turn,
               current.date >= last, current.date.timeIntervalSince(start.date) <= 6,
               Calendar.current.isDate(current.date, inSameDayAs: start.date) {
                albums[head.id, default: [head]].append(row)
            } else {
                rows.append(row)
                first = current
            }
            last = current?.date
        }
    }
}
