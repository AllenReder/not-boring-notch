// SOURCES: NotBoringNotch/models/MediaLineBuffer.swift
import Foundation

@main
struct MediaLineBufferTests {
    static func main() {
        var buffer = MediaLineBuffer(limit: 8)
        let bytes = Data("音乐\r\n\nx\ny".utf8)
        precondition(buffer.append(bytes.prefix(1)) == [])
        precondition(buffer.append(bytes.dropFirst()) == [Data("音乐".utf8), Data("x".utf8)])
        precondition(buffer.append(Data("\n".utf8)) == [Data("y".utf8)])
        precondition(buffer.append(Data(repeating: 1, count: 9)) == nil)
    }
}
