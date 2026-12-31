import SwiftUI
import PhotosUI

@MainActor final class PickResult { var value: Result<Movie?, Error>? }

// File loading (progress ke saath), size aur time ka format
enum Transfer {
    static func bytes(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    static func time(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : "\(s / 60)m \(s % 60)s"
    }

    static func copy(_ source: URL, to target: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let total = max(1, bytes(source))
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        if !FileManager.default.fileExists(atPath: target.path),
           !FileManager.default.createFile(atPath: target.path, contents: nil) { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        // Adhoori copy ho to wahi se aage
        var done = Int64(try output.seekToEnd())
        try input.seek(toOffset: UInt64(done))
        var more = true
        while more {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let data = try input.read(upToCount: 4 << 20), !data.isEmpty else { more = false; return }
                try output.write(contentsOf: data)
                done += Int64(data.count)
                progress(min(1, Double(done) / Double(total)))
            }
        }
    }
}
