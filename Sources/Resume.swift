import AVFoundation
import UIKit

// Video ko chhote tukdon me convert karta hai, taki call/minimize ke baad wahi se jaari rahe
@MainActor enum Resumable {
    static func run(_ url: URL, fps: Int, slow: Int, maxSide: Int, high: Bool, cool: Bool, trim: ClosedRange<Double>, audio: Bool = true,
                    bytes: @escaping (Int64, Double) -> Void = { _, _ in },
                    folder: URL? = nil, skipped: @escaping (Double) -> Void = { _ in },
                    progress: @escaping (Double) -> Void, hot: @escaping (Bool) -> Void) async throws -> URL {
        var parts: [URL] = []
        defer { if folder == nil { parts.forEach { try? FileManager.default.removeItem(at: $0) } } }
        let total = trim.upperBound - trim.lowerBound
        var from = trim.lowerBound
        while from < trim.upperBound - 0.01 {
            var to = min(from + 5, trim.upperBound)
            if trim.upperBound - to < 0.5 { to = trim.upperBound }
            // Pehle se bana tukda dobara nahi banta
            let saved = folder?.appending(path: "part-\(Int((from * 1000).rounded())).mov")
            if let saved, FileManager.default.fileExists(atPath: saved.path) {
                parts.append(saved)
                let share = (to - trim.lowerBound) / total
                skipped(share); progress(share)
                bytes(parts.reduce(0) { $0 + Transfer.bytes($1) }, share)
                from = to
                continue
            }
            var tries = 0
            while true {
                while UIApplication.shared.applicationState == .background {
                    try await Task.sleep(for: .seconds(1))
                }
                do {
                    let done = from - trim.lowerBound, size = to - from
                    let part = try await Converter.run(url, fps: fps, slow: slow, maxSide: maxSide, high: high,
                        cool: cool, trim: from...to, progress: { progress((done + $0 * size) / total) }, hot: hot)
                    if let saved {
                        try FileManager.default.moveItem(at: part, to: saved)
                        parts.append(saved)
                    } else { parts.append(part) }
                    bytes(parts.reduce(0) { $0 + Transfer.bytes($1) }, (to - trim.lowerBound) / total)
                    break
                } catch {
                    try Task.checkCancellation()
                    // Background me fail hona ginti me nahi aata
                    if UIApplication.shared.applicationState == .active { tries += 1 }
                    if tries >= 3 { throw error }
                    try await Task.sleep(for: .seconds(2))
                }
            }
            from = to
        }
        while UIApplication.shared.applicationState == .background { try await Task.sleep(for: .seconds(1)) }
        return try await join(parts, source: url, slow: slow, trim: trim, audio: audio)
    }

    static func join(_ parts: [URL], source: URL, slow: Int, trim: ClosedRange<Double>, audio keepAudio: Bool) async throws -> URL {
        let mix = AVMutableComposition()
        guard let video = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure("Could not join video") }
        var cursor = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure("Could not join video") }
            let (range, turn) = try await track.load(.timeRange, .preferredTransform)
            try video.insertTimeRange(range, of: track, at: cursor)
            video.preferredTransform = turn
            cursor = cursor + range.duration
        }
        let original = AVURLAsset(url: source)
        if keepAudio, slow == 1, let audio = try await original.loadTracks(withMediaType: .audio).first,
           let track = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let wanted = CMTimeRange(start: CMTime(seconds: trim.lowerBound, preferredTimescale: 600),
                                     duration: cursor)
            let part = try await audio.load(.timeRange).intersection(wanted)
            try track.insertTimeRange(part, of: audio, at: .zero)
        }
        let output = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough)
        else { throw Failure("Could not join video") }
        try await export.export(to: output, as: .mov)
        return output
    }
}
