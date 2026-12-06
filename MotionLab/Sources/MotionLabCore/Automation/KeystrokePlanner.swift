import Foundation

/// Turns the profile's test text into a looping sequence of keystrokes.
///
/// Control characters are dropped. Newlines and tabs are only kept when explicitly allowed,
/// so a test never submits a form or moves focus by accident.
public struct KeystrokePlanner: Sendable {
    public let keystrokes: [Keystroke]
    private var index = 0

    public init(text: String, allowReturnAndTab: Bool) {
        var result: [Keystroke] = []
        for character in text {
            if character == "\n" || character == "\r" || character == "\r\n" {
                if allowReturnAndTab { result.append(.returnKey) }
            } else if character == "\t" {
                if allowReturnAndTab { result.append(.tab) }
            } else if character.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                result.append(.text(String(character)))
            }
        }
        keystrokes = result
    }

    public var isEmpty: Bool { keystrokes.isEmpty }

    /// The next keystroke, wrapping around at the end of the text.
    public mutating func next() -> Keystroke? {
        guard !keystrokes.isEmpty else { return nil }
        defer { index = (index + 1) % keystrokes.count }
        return keystrokes[index]
    }

    /// Steps back one keystroke so that a withheld keystroke is retried next time.
    public mutating func rewind() {
        guard !keystrokes.isEmpty else { return }
        index = (index - 1 + keystrokes.count) % keystrokes.count
    }
}
