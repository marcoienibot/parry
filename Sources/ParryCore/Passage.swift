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
    /// Ignore a couple of points of rounding at a style boundary.
    static func gapOnSameLine(_ a: CGRect, _ b: CGRect) -> CGFloat? {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard overlap > min(a.height, b.height) / 2 else { return nil }
        let gap = max(a.minX - b.maxX, b.minX - a.maxX)
        return gap <= 2 ? 0 : gap
    }

    package static func areNeighbors(_ a: CGRect, _ b: CGRect) -> Bool {
        gapOnSameLine(a, b) == 0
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
