import AVFoundation
import VideoToolbox

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum Converter {
    static func run(_ url: URL, fps: Int, slow: Int, maxSide: Int, high: Bool, cool: Bool, trim: ClosedRange<Double>,
                    progress: @escaping (Double) -> Void, hot: @escaping (Bool) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure("No video found") }
        let (size, transform, range, nominal) = try await track.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
        // fps 0 = "2x frames": har do asli frames ke beech ek naya
        let double = fps == 0
        let rate = double ? max(1, Int((Double(nominal) * 2 / Double(slow)).rounded())) : fps
        let scale = min(1, Double(maxSide) / Double(min(size.width, size.height)))
        let width = Int(size.width * scale) / 2 * 2, height = Int(size.height * scale) / 2 * 2
        var turned = transform
        turned.tx *= scale; turned.ty *= scale

        guard let config = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height,
            usePrecomputedFlow: false, qualityPrioritization: high ? .quality : .normal, revision: .revision1)
        else { throw Failure("This resolution is not supported. Try a 1080p video.") }

        var attributes = config.sourcePixelBufferAttributes as [String: Any]
        let key = kCVPixelBufferPixelFormatTypeKey as String
        let format = (attributes[key] as? [OSType])?.first ?? (attributes[key] as? OSType)
            ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        attributes[key] = format
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height

        let clip = CMTimeRange(
            start: range.start + CMTime(seconds: trim.lowerBound, preferredTimescale: 600),
            end: range.start + CMTime(seconds: trim.upperBound, preferredTimescale: 600)).intersection(range)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = clip
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: attributes)
        reader.add(source)

        let silent = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * rate / (high ? 5 : 8)]])
        input.transform = turned
        input.expectsMediaDataInRealTime = false
        var outputAttributes = config.destinationPixelBufferAttributes as [String: Any]
        outputAttributes[key] = format
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: outputAttributes)
        writer.add(input)

        guard reader.startReading(), writer.startWriting() else { throw writer.error ?? reader.error ?? Failure("Could not start") }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer {
            if !finished { writer.cancelWriting(); reader.cancelReading(); try? FileManager.default.removeItem(at: silent) }
        }

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        var index = 0
        let step = 1.0 / Double(fps * slow)
        let start = clip.start.seconds, duration = clip.duration.seconds

        func write(_ buffer: CVPixelBuffer, at time: CMTime? = nil) async throws {
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? Failure("Write failed") }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(buffer, withPresentationTime: time ?? CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
            else { throw writer.error ?? Failure("Write failed") }
            index += 1
        }

        // 2x mode me asli timestamps rehte hain
        func outputTime(_ seconds: Double) -> CMTime {
            CMTime(seconds: max(0, seconds - start) * Double(slow), preferredTimescale: 600000)
        }

        var current = source.copyNextSampleBuffer()
        while let a = current, let first = CMSampleBufferGetImageBuffer(a) {
            try Task.checkCancellation()
            // Phone zyada garam ho to thanda hone tak ruko
            var paused = false
            while [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) {
                if !paused { paused = true; hot(true) }
                try await Task.sleep(for: .seconds(2))
            }
            if paused { hot(false) }
            // Halki garmi par thoda dheere chalo
            if ProcessInfo.processInfo.thermalState == .fair { try await Task.sleep(for: .milliseconds(15)) }
            if cool { try await Task.sleep(for: .milliseconds(40)) }
            let next = source.copyNextSampleBuffer()
            let ta = a.presentationTimeStamp.seconds
            let tb = next?.presentationTimeStamp.seconds ?? (start + duration)
            if double {
                try await write(first, at: outputTime(ta))
                if let b = next, let second = CMSampleBufferGetImageBuffer(b) {
                    let half = (ta + tb) / 2
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
                    guard let buffer,
                          let middle = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: CMTime(seconds: half, preferredTimescale: 600000)),
                          let f1 = VTFrameProcessorFrame(buffer: first, presentationTimeStamp: a.presentationTimeStamp),
                          let f2 = VTFrameProcessorFrame(buffer: second, presentationTimeStamp: b.presentationTimeStamp),
                          let parameters = VTFrameRateConversionParameters(sourceFrame: f1, nextFrame: f2,
                              opticalFlow: nil, interpolationPhase: [0.5], submissionMode: .random, destinationFrames: [middle])
                    else { throw Failure("Frame processing failed") }
                    try await processor.process(parameters: parameters)
                    try await write(middle.buffer, at: outputTime(half))
                }
                progress(max(0, min((tb - start) / duration, 1)))
                current = next
                continue
            }
            var t = start + Double(index) * step
            var planned = index
            var phases: [Float] = []
            var frames: [VTFrameProcessorFrame] = []
            while t < tb - 0.000001 {
                let phase = Float((t - ta) / (tb - ta))
                if next != nil, phase > 0.02 {
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
                    guard let buffer, let frame = VTFrameProcessorFrame(buffer: buffer,
                        presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 600000))
                    else { throw Failure("Not enough memory") }
                    phases.append(phase); frames.append(frame)
                } else {
                    try await write(first)
                }
                planned += 1
                t = start + Double(planned) * step
            }
            if !frames.isEmpty, let b = next, let second = CMSampleBufferGetImageBuffer(b) {
                guard let f1 = VTFrameProcessorFrame(buffer: first, presentationTimeStamp: a.presentationTimeStamp),
                      let f2 = VTFrameProcessorFrame(buffer: second, presentationTimeStamp: b.presentationTimeStamp),
                      let parameters = VTFrameRateConversionParameters(sourceFrame: f1, nextFrame: f2,
                          opticalFlow: nil, interpolationPhase: phases, submissionMode: .random, destinationFrames: frames)
                else { throw Failure("Frame processing failed") }
                try await processor.process(parameters: parameters)
                for frame in frames { try await write(frame.buffer) }
            }
            progress(max(0, min((tb - start) / duration, 1)))
            current = next
        }
        if reader.status == .failed { throw reader.error ?? Failure("Read failed") }
        input.markAsFinished()
        if double { writer.endSession(atSourceTime: outputTime(start + duration)) }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Failure("Save failed") }
        finished = true

        return silent
    }
}
