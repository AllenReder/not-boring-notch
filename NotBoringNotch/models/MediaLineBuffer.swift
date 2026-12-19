import Foundation

/// Split the byte stream before decoding UTF-8. A pipe read can split even a single scalar.
struct MediaLineBuffer {
    private var pending = Data()
    let limit: Int

    init(limit: Int = 16 * 1024 * 1024) {
        self.limit = limit
    }

    mutating func append(_ bytes: Data) -> [Data]? {
        var result = [Data]()
        for part in bytes.split(separator: 10, omittingEmptySubsequences: false) {
            if part.startIndex != bytes.startIndex {
                if pending.last == 13 { pending.removeLast() }
                if !pending.isEmpty { result.append(pending) }
                pending = Data()
            }
            guard pending.count + part.count <= limit else { return nil }
            pending.append(part)
        }
        return result
    }
}
