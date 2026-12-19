import AppKit
import SwiftUI
@testable import HermesKit

/// SwiftUI does not consistently expose selectable text as an AppKit accessibility
/// value across SDKs. Mark the laid-out message only in the offline test binary.
struct HermesHistoryMarker: NSViewRepresentable {
    let id: Int

    final class Marker: NSView {
        var messageID: Int?
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.messageID = id }
}

/// Exercise the live scroll view and its real paging button without reading the desktop.
@MainActor
enum HermesHistoryTests {
    static func run() async throws {
        let store = HermesChatStore.shared
        guard store.demo, let chat = store.thread else { fatalError("Expected a visible demo chat") }
        let history = chat.state
        let questions = chat.sideQuestions
        defer {
            chat.state = history
            chat.sideQuestions = questions
        }
        let messages = (1...55).map { number in
            // The second prepend also removes the paging button and adds rows
            // of different heights, so a fixed row-height estimate cannot pass.
            let extra = number <= 15 ? String(repeating: "\nMore text", count: number % 3) : ""
            return HistoryMessage(role: number.isMultiple(of: 2) ? "assistant" : "user",
                                  text: "Message \(number) 第\(number)条消息" + extra)
        }
        chat.sideQuestions = []
        chat.state = ThreadState(history: messages, running: false)
        let rows = Dictionary(uniqueKeysWithValues: chat.state.items.enumerated().map { ($0.element.id, $0.offset + 1) })
        let size = CGSize(width: 706, height: 630)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HermesChatView(onClose: { fatalError("Unexpected close") })
            .environment(HermesAttachmentPicker()).environment(HermesImagePreview())
            .frame(width: size.width, height: size.height))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        func descendants(_ root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { descendants($0) }
        }
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            if condition() { return }
            guard let scroll = transcript(), let document = scroll.documentView else {
                preconditionFailure("No transcript mounted", line: line)
            }
            let remaining = document.bounds.maxY - scroll.documentVisibleRect.maxY
            preconditionFailure("Paged history timed out. Visible rows \(visibleRows(in: scroll)), " +
                                "distance to bottom \(remaining), " +
                                "viewport \(scroll.documentVisibleRect), document \(document.bounds)", line: line)
        }
        func transcript() -> NSScrollView? {
            descendants(host).compactMap { $0 as? NSScrollView }.first { $0.bounds.width >= size.width - 1 }
        }
        try await wait { (transcript()?.documentView?.bounds.height ?? 0) > size.height }
        guard let scroll = transcript(), let document = scroll.documentView else { fatalError("Missing history") }

        func visibleRows(in scroll: NSScrollView) -> [Int] {
            guard let document = scroll.documentView else { return [] }
            let viewport = scroll.documentVisibleRect
            return descendants(document).compactMap { view -> (Int, CGFloat)? in
                guard let marker = view as? HermesHistoryMarker.Marker, !marker.isHiddenOrHasHiddenAncestor,
                      let id = marker.messageID, let row = rows[id] else { return nil }
                let bounds = document.convert(view.bounds, from: view)
                return viewport.intersection(bounds).height > 1 ? (row, bounds.minY) : nil
            }.sorted { $0.1 < $1.1 }.map(\.0)
        }

        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        func scrollToEdge(top: Bool) async throws {
            for _ in 0..<12 {
                let viewport = scroll.documentVisibleRect
                let remaining = top ? viewport.minY : document.bounds.maxY - viewport.maxY
                if remaining <= 1 { break }
                let amount = Int32(min(500, ceil(remaining))) * (top ? 1 : -1)
                for phase in [1, 2, 4] {
                    let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                        wheel1: phase == 2 ? amount : 0, wheel2: 0, wheel3: 0)!
                    input.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                    scroll.scrollWheel(with: NSEvent(cgEvent: input)!)
                    // macOS still sends wheel phases when locked, but suppresses movement.
                    if locked && phase == 2 {
                        let clip = scroll.contentView
                        let bounds = clip.bounds.offsetBy(dx: 0, dy: -CGFloat(amount))
                        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                        scroll.reflectScrolledClipView(clip)
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }

        func atLatest() -> Bool {
            document.bounds.maxY - scroll.documentVisibleRect.maxY <= 12 && visibleRows(in: scroll).last == 55
        }
        try await wait(atLatest)
        for first in [36, 16] {
            try await scrollToEdge(top: true)
            try await wait { scroll.documentVisibleRect.minY <= 1 && visibleRows(in: scroll).first == first }
            let previousHeight = document.bounds.height
            let point = document.convert(NSPoint(x: document.bounds.midX, y: document.bounds.minY + 17), to: nil)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await wait { document.bounds.height > previousHeight + scroll.bounds.height }
            try await Task.sleep(for: .milliseconds(350))
            let visible = visibleRows(in: scroll)
            precondition(abs((visible.first ?? 0) - first) <= 1,
                         "Loading history lost the reading position at row \(first), now showing \(visible)")
        }
        try await scrollToEdge(top: true)
        try await wait { scroll.documentVisibleRect.minY <= 1 && visibleRows(in: scroll).first == 1 }
        try await scrollToEdge(top: false)
        try await wait(atLatest)
        print("Passed: 55 messages, two history loads, anchored rows 36 and 16, first and latest messages")
    }
}
