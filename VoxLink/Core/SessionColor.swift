import Foundation

/// A session's color: its name hashed into a fixed palette of eight, so the same name keeps its color on every
/// launch and every phone. The palette itself lives with the views; this only picks the index.
enum SessionColor {
    static let count = 8

    static func index(for name: String) -> Int {
        Int(fnv1a(name.lowercased()) % UInt32(count))
    }

    /// FNV-1a, 32 bit, over the UTF-8 bytes.
    static func fnv1a(_ s: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in s.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }
}
