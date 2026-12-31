import AVFoundation
import ffmpegkit

enum ConvertError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        if case .failed(let log) = self { return String(log.suffix(600)) }
        return nil
    }
}

enum MKVConverter {
    private static func tempMP4(_ tag: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(tag)-\(UUID().uuidString).mp4")
    }

    private static func run(_ args: [String], duration: Double = 0,
                            progress: (@Sendable (Double) -> Void)? = nil) async throws {
        // FFmpeg apni progress is file me likhta hai
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        let watcher = Task.detached {
            while !Task.isCancelled {
                if duration > 0, let text = try? String(contentsOf: log, encoding: .utf8),
                   let line = text.split(separator: "\n").last(where: { $0.hasPrefix("out_time_us=") }),
                   let micro = Double(line.dropFirst(12)) {
                    progress?(max(0, min(1, micro / 1_000_000 / duration)))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { watcher.cancel(); try? FileManager.default.removeItem(at: log) }
        let args = ["-progress", log.path] + args
        try await Task.detached(priority: .userInitiated) {
            let session = FFmpegKit.execute(withArguments: args)
            let code = session?.getReturnCode()
            if ReturnCode.isCancel(code) { throw CancellationError() }
            guard ReturnCode.isSuccess(code) else {
                throw ConvertError.failed(session?.getOutput() ?? "FFmpeg failed")
            }
        }.value
    }

    private static let encode = ["-c:v", "h264_videotoolbox", "-b:v", "16M",
                                 "-allow_sw", "1"]

    private static func canPlay(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let ok = try? await track.load(.isDecodable) else { return false }
        return ok
    }

    /// MKV -> MP4, saare audio tracks ke saath. Pehle 10s ke tukde bante hain,
    /// taaki app band hone par aakhri poore tukde se aage chale
    static func makePlayable(_ input: URL, work: URL,
                             resumed: @escaping @Sendable (Double) -> Void,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let output = tempMP4("play")
        let info = FFprobeKit.getMediaInformation(input.path)?.getMediaInformation()
        let streams = info?.getStreams() as? [StreamInformation] ?? []
        let duration = Double(info?.getDuration() ?? "") ?? 0
        let first = Double(info?.getStartTime() ?? "") ?? 0
        let codecs = streams.filter { $0.getType() == "audio" }.map { $0.getCodec() ?? "" }
        // Har track alag: AAC/AC3/EAC3/MP3/ALAC copy, baaki (DTS, TrueHD...) AAC
        var audio = ["-c:a", "copy"]
        for (i, codec) in codecs.enumerated() where !["aac", "ac3", "eac3", "mp3", "alac"].contains(codec) {
            audio += ["-c:a:\(i)", "aac", "-b:a:\(i)", "256k"]
        }
        let videos = [
            ["-c:v", "copy"],
            ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p",
             "-force_key_frames", "expr:gte(t,n_forced*2)"] + encode
        ]
        var lastError: Error = ConvertError.failed("Ye video convert nahi hui")
        for (number, video) in videos.enumerated() {
            let folder = work.appendingPathComponent("mkv-\(number)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                for subs in [["-map", "0:s?", "-c:s", "copy"], ["-sn"]] {
                    do {
                        try await split(input, folder: folder, copy: number == 0, args: subs + video + audio,
                                        first: first, duration: duration, resumed: resumed, progress: progress)
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if subs == ["-sn"] { throw error }
                    }
                }
                // Tukde jodo (sirf copy)
                for tag in [["-tag:v", "hvc1"], []] {
                    for subs in [["-c:s", "mov_text"], ["-sn"]] {
                        do {
                            try await run(["-y", "-f", "concat", "-safe", "0",
                                           "-i", folder.appendingPathComponent("join.txt").path,
                                           "-map", "0", "-c", "copy"] + tag + subs
                                          + ["-movflags", "+faststart", output.path])
                            if await canPlay(output) {
                                try? FileManager.default.removeItem(at: folder)
                                return output
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            lastError = error
                        }
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Input ko tukdo me likhta hai; jo tukde ban chuke hain unke aage se
    private static func split(_ input: URL, folder: URL, copy: Bool, args: [String], first: Double, duration: Double,
                              resumed: @Sendable (Double) -> Void,
                              progress: @escaping @Sendable (Double) -> Void) async throws {
        let done = folder.appendingPathComponent("done.txt")   // naam,end
        let list = folder.appendingPathComponent("list.csv")   // FFmpeg ki list
        let join = folder.appendingPathComponent("join.txt")
        if FileManager.default.fileExists(atPath: join.path) { return }

        func merge() throws -> [(name: String, end: Double)] {
            var parts: [(name: String, end: Double)] = []
            for line in ((try? String(contentsOf: done, encoding: .utf8)) ?? "").split(separator: "\n") {
                let f = line.split(separator: ",")
                if f.count == 2, let end = Double(f[1]) { parts.append((String(f[0]), end)) }
            }
            // Aakhri adhoori line chhodo
            let lines = ((try? String(contentsOf: list, encoding: .utf8)) ?? "").components(separatedBy: "\n").dropLast()
            var shift = 0.0
            if parts.isEmpty, let name = lines.first?.split(separator: ",").first {
                // Pehli baar FFmpeg B-frame delay jodta hai, use ghatao
                let streams = FFprobeKit.getMediaInformation(folder.appendingPathComponent(String(name)).path)?
                    .getMediaInformation()?.getStreams() as? [StreamInformation] ?? []
                let start = streams.first { $0.getType() == "video" }?.getStringProperty("start_time")
                shift = max(0, (Double(start ?? "") ?? 0) - first)
            }
            for line in lines {
                let f = line.split(separator: ",")
                if f.count == 3, let end = Double(f[2]), !parts.contains(where: { $0.name == f[0] }) {
                    parts.append((String(f[0]), end - shift))
                }
            }
            try parts.map { "\($0.name),\($0.end)\n" }.joined().write(to: done, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: list)
            return parts
        }

        let old = try merge()
        var seek: [String] = []
        if let end = old.last?.end {
            // copy me keyframe tak peeche jata hai, isliye thoda aage seek
            seek = copy ? ["-ss", String(end - first + 0.15), "-noaccurate_seek"] : ["-ss", String(end - first)]
            if duration > 0 { resumed(min(1, (end - first) / duration)) }
        }
        try await run(["-y"] + seek + ["-copyts", "-i", input.path, "-map", "0:V:0", "-map", "0:a?"] + args
                      + ["-f", "segment", "-segment_time", "10", "-segment_format", "matroska",
                         "-reset_timestamps", "1", "-segment_list", list.path, "-segment_list_type", "csv",
                         "-segment_start_number", String(old.count),
                         folder.appendingPathComponent("seg%05d.mkv").path],
                      duration: duration, progress: progress)
        var last = first
        var text = ""
        for part in try merge() {
            text += "file '\(part.name)'\nduration \(max(0, part.end - last))\n"
            last = part.end
        }
        try text.write(to: join, atomically: true, encoding: .utf8)
    }

    /// 60 fps video me MP4 ke saare audio aur subtitle tracks wapas jodo (copy)
    static func addTracks(to video: URL, from source: URL, trim: ClosedRange<Double>) async throws -> URL {
        let output = tempMP4("60fps")
        try await run(["-y", "-i", video.path,
                       "-ss", String(trim.lowerBound), "-t", String(trim.upperBound - trim.lowerBound),
                       "-i", source.path,
                       "-map", "0:v:0", "-map", "1:a?", "-map", "1:s?",
                       "-c", "copy", "-tag:v", "hvc1", "-movflags", "+faststart", output.path])
        return output
    }
}
