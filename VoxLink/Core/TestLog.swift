import Foundation

/// The test's log on the phone. Each line is written to disk at once, so it survives the app being stopped.
final class TestLog {
    private let file: URL
    private let lock = NSLock()
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(file: URL) {
        self.file = file
    }

    func add(_ text: String, at date: Date = Date()) {
        let line = "\(formatter.string(from: date))  \(text.replacingOccurrences(of: "\n", with: " "))\n"
        let bytes = Data(line.utf8)
        lock.lock(); defer { lock.unlock() }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: bytes)
        } else {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? bytes.write(to: file, options: .atomic)
        }
    }

    /// "HH:mm:ss  text", oldest first, earlier launches included.
    var lines: [String] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: file) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: file)
    }
}
