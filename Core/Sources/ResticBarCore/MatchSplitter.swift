import Foundation

/// Takes apart what `restic find --json` prints, as it comes. That is one array in one line, which can be hundreds of
/// megabytes long: `[{"matches":[{…},{…}],"hits":2,"snapshot":"…"},{…}]`. restic writes each match when it finds it, and the
/// backup's identifier after the last one. For a folder it can't load it prints plain text in between.
struct MatchSplitter {
    enum Part: Equatable {
        /// One match, as JSON.
        case match(Data)
    }

    /// There was text that isn't JSON: restic passed over something.
    private(set) var hadText = false

    private var depth = 0
    private var inString = false
    private var escaped = false
    private var inText = false
    /// A match, as far as it has come.
    private var kept: [UInt8] = []

    mutating func feed(_ bytes: UnsafeRawBufferPointer, _ found: (Part) -> Void) {
        for byte in bytes { take(byte, found) }
    }

    private mutating func take(_ byte: UInt8, _ found: (Part) -> Void) {
        if inText {
            inText = byte != 0x0A
            return
        }
        let keeps = depth >= 4
        if inString {
            if keeps { kept.append(byte) }
            if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
            return
        }
        switch byte {
        case 0x22:
            inString = true
            if keeps { kept.append(byte) }
        case 0x7B, 0x5B: // { [
            depth += 1
            if depth == 4 { kept = [] }
            if depth >= 4 { kept.append(byte) }
        case 0x7D, 0x5D: // } ]
            if depth >= 4 { kept.append(byte) }
            depth -= 1
            if depth == 3 {
                found(.match(Data(kept)))
                kept = []
            }
        default:
            // Outside a match there are only names in quotes and numbers: a letter or a dot begins a line of text.
            if depth < 4, byte == 0x2E || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x7A) {
                hadText = true
                inText = true
            } else if keeps {
                kept.append(byte)
            }
        }
    }
}
