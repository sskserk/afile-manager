import Foundation

/// A colored span of the whole text, in UTF-16 offsets.
public struct HighlightSpan: Sendable, Equatable {
    public let range: NSRange
    public let kind: SyntaxTokenKind
}

/// The viewer's and editor's lazy highlighter (009 research R3): line starts, and each line's end
/// state computed forward only as far as asked. A far jump restarts a little above the asked
/// line instead of scanning the whole file.
public final class HighlightDocument {
    public let language: SyntaxLanguage
    public private(set) var lines: LineMap
    /// `endStates[i]`: the state after line `i`, known for a prefix of the file.
    private var endStates: [LineState] = []

    /// More than this many unknown lines before the asked one: restart instead of scanning.
    static let farJump = 5000
    /// Lines scanned above a far-jump target, starting from the normal state.
    static let restartAbove = 200

    public init(language: SyntaxLanguage, text: NSString) {
        self.language = language
        lines = LineMap(text)
    }

    public var lineCount: Int { lines.count }

    /// How many lines' end states are known (for tests).
    var knownLines: Int { endStates.count }

    /// The text changed from `offset` on (010): the line starts are rebuilt and the states after
    /// the changed line are forgotten.
    public func invalidate(from offset: Int, text: NSString) {
        lines = LineMap(text)
        let line = lines.line(containing: min(offset, max(text.length, 0)))
        if line < endStates.count { endStates.removeSubrange(line...) }
    }

    /// Spans for `range` of lines (clamped), each line tokenized from the right start state.
    public func spans(lines range: Range<Int>, text: NSString) -> [HighlightSpan] {
        guard language != .plain else { return [] }
        let lower = max(0, min(range.lowerBound, lines.count))
        let upper = max(lower, min(range.upperBound, lines.count))
        var state = startState(of: lower, text: text)
        var out: [HighlightSpan] = []
        for line in lower..<upper {
            let lineRange = lines.range(ofLine: line, in: text)
            if lineRange.length <= ViewerLimits.maxColoredLine {
                let units = Self.units(text, lineRange)
                let (tokens, end) = SyntaxTokenizer.tokenize(units, language: language, state: state)
                for token in tokens where token.length > 0 {
                    out.append(HighlightSpan(range: NSRange(location: lineRange.location + token.start, length: token.length),
                                             kind: token.kind))
                }
                state = end
            }
            if line == endStates.count { endStates.append(state) }
        }
        return out
    }

    /// The state line `line` starts in.
    func startState(of line: Int, text: NSString) -> LineState {
        if line == 0 { return .normal }
        if line - 1 < endStates.count { return endStates[line - 1] }
        if line - endStates.count > Self.farJump {
            var state = LineState.normal
            for index in max(0, line - Self.restartAbove)..<line {
                state = advance(index, from: state, text: text)
            }
            return state
        }
        var state = endStates.last ?? .normal
        for index in endStates.count..<line {
            state = advance(index, from: state, text: text)
            endStates.append(state)
        }
        return state
    }

    private func advance(_ line: Int, from state: LineState, text: NSString) -> LineState {
        let lineRange = lines.range(ofLine: line, in: text)
        guard lineRange.length <= ViewerLimits.maxColoredLine else { return state }
        return SyntaxTokenizer.tokenize(Self.units(text, lineRange), language: language, state: state).end
    }

    private static func units(_ text: NSString, _ range: NSRange) -> [UInt16] {
        var buffer = [UInt16](repeating: 0, count: range.length)
        if range.length > 0 { text.getCharacters(&buffer, range: range) }
        return buffer
    }
}
