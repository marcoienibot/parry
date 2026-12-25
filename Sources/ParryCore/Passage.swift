import CoreGraphics
import Foundation

/// Bounds are in global Quartz points (origin at the top left of the primary display).
/// Ranges are UTF-16 offsets into the passage, as used by Accessibility and AVSpeechSynthesizer.
public struct TextBox: Equatable, Sendable {
    public let range: NSRange
    public let rect: CGRect
    public init(range: NSRange, rect: CGRect) {
        self.range = range
        self.rect = rect
    }

    /// Two text runs may have different font sizes and either writing direction.
    package static func areNeighbors(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let gap = max(a.minX - b.maxX, b.minX - a.maxX)
        let height = min(a.height, b.height)
        return overlap > height / 2 && gap < height * 1.25
    }
}

public struct Passage: Equatable, Sendable {
    public let text: String
    public let words: [TextBox]
    public let lines: [TextBox]
    public let isSelection: Bool
    public init(text: String, words: [TextBox] = [], lines: [TextBox] = [], isSelection: Bool = false) {
        self.text = text
        self.words = words
        self.lines = lines
        self.isSelection = isSelection
    }
}
