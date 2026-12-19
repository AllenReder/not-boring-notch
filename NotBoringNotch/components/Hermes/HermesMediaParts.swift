import Foundation

/// Split delivery markers from chat text before the bubble applies its own Markdown styling.
/// Keep the parts in message order, including media between two paragraphs.
enum HermesMediaParts: Equatable {
    case text(String)
    case image(String)
    case audio(String)
    case file(String)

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

    static func reply(_ message: String) -> [Self] {
        guard message.contains("MEDIA:") || message.contains("![") || message.contains("[[")
                || message.contains("/") else { return [.text(message)] }
        var parts: [Self] = []
        var pending: [String] = []
        var fence: String?
        func flush() {
            let words = pending.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { parts.append(.text(words)) }
            pending.removeAll(keepingCapacity: true)
        }
        let lines = message.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let active = fence {
                if trimmed.hasPrefix(active) { fence = nil }
                pending.append(line)
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                pending.append(line)
                continue
            }
            if trimmed == "[[audio_as_voice]]" || trimmed == "[[as_document]]" { continue }
            let explicit = trimmed.hasPrefix("MEDIA:")
            let path = unquoted(explicit ? String(trimmed.dropFirst(6)) : trimmed)
            if !path.isEmpty && (explicit || isStandaloneFile(path)) {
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
                guard let token = Range(match.range, in: line), let target = Range(match.range(at: 1), in: line),
                      line[..<token.lowerBound].filter({ $0 == "`" }).count.isMultiple(of: 2)
                else { continue }
                let raw = String(line[target]).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                guard let url = URL(string: raw), url.scheme == nil || url.isFileURL || webURL(raw) != nil else { continue }
                pending.append(String(line[start..<token.lowerBound]))
                flush()
                parts.append(.image(webURL(raw) == nil ? url.path : raw))
                start = token.upperBound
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

    private static func isStandaloneFile(_ path: String) -> Bool {
        guard path.hasPrefix("/") || path.hasPrefix("~/") else { return false }
        if case .file = attachment(path) { return false }
        return true
    }
}
