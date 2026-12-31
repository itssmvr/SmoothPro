import SwiftUI
import AVFoundation
import VideoToolbox
import PhotosUI
import UniformTypeIdentifiers

final class VideoSurface: UIView {
    let video = AVSampleBufferDisplayLayer()
    var angle: CGFloat = 0 { didSet { setNeedsLayout() } }
    override init(frame: CGRect) { super.init(frame: frame); layer.addSublayer(video); clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let turned = abs(sin(angle)) > 0.5
        video.setAffineTransform(.identity)
        video.bounds = CGRect(x: 0, y: 0, width: turned ? bounds.height : bounds.width,
                              height: turned ? bounds.width : bounds.height)
        video.position = CGPoint(x: bounds.midX, y: bounds.midY)
        video.setAffineTransform(CGAffineTransform(rotationAngle: angle))
    }
}

struct Surface: UIViewRepresentable {
    let view: VideoSurface
    func makeUIView(context: Context) -> VideoSurface { view }
    func updateUIView(_ uiView: VideoSurface, context: Context) {}
}

@MainActor final class LiveEngine: NSObject, ObservableObject {
    let surface = VideoSurface()
    let player = AVPlayer()
    @Published var time = 0.0
    @Published var length = 0.0
    @Published var playing = false
    @Published var live = true
    @Published var info = ""
    var rate: Float = 1
    @Published var audios: [String] = []
    @Published var audio = 0
    private var group: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    @Published var subtitles: [String] = []
    @Published var subtitle = -1
    @Published var line = ""
    private var tracks: [AVAssetTrack] = []
    var dragging = false
    private var output: AVPlayerItemVideoOutput?
    private var link: CADisplayLink?
    private var processor: VTFrameProcessor?
    private var pool: CVPixelBufferPool?
    private var previous: (buffer: CVPixelBuffer, time: CMTime)?
    private var busy = false
    private var took = 0.0
    private var detail = ""
    private var shown = 0
    private var counted = CACurrentMediaTime()

    func open(_ url: URL) async {
        close()
        do {
            let asset = AVURLAsset(url: url)
            guard (try? await asset.load(.isPlayable)) == true,
                  let track = try await asset.loadTracks(withMediaType: .video).first
            else { info = "This format is not supported. Convert it to MP4 first."; return }
            let (size, turn) = try await track.load(.naturalSize, .preferredTransform)
            length = try await asset.load(.duration).seconds
            let scale = min(1, 720 / min(size.width, size.height))
            let width = Int(size.width * scale) / 2 * 2, height = Int(size.height * scale) / 2 * 2

            detail = "\(width)x\(height), source \(Int(try await track.load(.nominalFrameRate).rounded())) fps"
            var attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            if VTLowLatencyFrameInterpolationConfiguration.isSupported,
               let config = VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height,
                                                                        numberOfInterpolatedFrames: 1),
               let engine = try? Self.start(config) {
                processor = engine
                attributes = config.sourcePixelBufferAttributes as [String: Any]
                var target = config.destinationPixelBufferAttributes as [String: Any]
                for key in [kCVPixelBufferPixelFormatTypeKey as String] {
                    if let list = attributes[key] as? [OSType] { attributes[key] = list.first }
                    if let list = target[key] as? [OSType] { target[key] = list.first }
                }
                target[kCVPixelBufferWidthKey as String] = width
                target[kCVPixelBufferHeightKey as String] = height
                CVPixelBufferPoolCreate(nil, nil, target as CFDictionary, &pool)
            } else {
                info = "Live smoothing is not supported for this video"
            }
            attributes[kCVPixelBufferWidthKey as String] = width
            attributes[kCVPixelBufferHeightKey as String] = height

            let item = AVPlayerItem(asset: asset)
            let out = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
            item.add(out)
            output = out
            surface.angle = atan2(turn.b, turn.a)
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.replaceCurrentItem(with: item)
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            toggle()
            tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            group = (try? await asset.loadMediaSelectionGroup(for: .audible)) ?? nil
            if let group, group.options.count > 1 {
                audios = group.options.map { $0.displayName }
            } else {
                group = nil
                var names: [String] = []
                for (index, sound) in tracks.enumerated() {
                    let code = (try? await sound.load(.languageCode)) ?? nil
                    let name = code.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
                    names.append("Track \(index + 1)" + (name.map { ": " + $0 } ?? ""))
                }
                audios = names
            }
            chooseAudio(0)
            let words = AVPlayerItemLegibleOutput()
            words.suppressesPlayerRendering = true
            words.setDelegate(self, queue: .main)
            item.add(words)
            subtitleGroup = (try? await asset.loadMediaSelectionGroup(for: .legible)) ?? nil
            subtitles = subtitleGroup?.options.map { $0.displayName } ?? []
            chooseSubtitle(-1)
        } catch { info = error.localizedDescription }
    }

    private static func start(_ config: VTLowLatencyFrameInterpolationConfiguration) throws -> VTFrameProcessor {
        let engine = VTFrameProcessor()
        try engine.startSession(configuration: config)
        return engine
    }

    func close() {
        link?.invalidate(); link = nil
        player.pause(); player.replaceCurrentItem(with: nil)
        processor?.endSession(); processor = nil
        pool = nil; previous = nil; output = nil; playing = false; info = ""
    }

    func chooseAudio(_ index: Int) {
        guard let item = player.currentItem, audios.indices.contains(index) else { return }
        audio = index
        if let group {
            item.select(group.options[index], in: group)
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = tracks.enumerated().map { position, track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(position == index ? 1 : 0, at: .zero)
                return parameters
            }
            item.audioMix = mix
        }
    }

    // -1 matlab subtitle band
    func chooseSubtitle(_ index: Int) {
        subtitle = index; line = ""
        guard let item = player.currentItem, let subtitleGroup else { return }
        item.select(subtitles.indices.contains(index) ? subtitleGroup.options[index] : nil, in: subtitleGroup)
    }

    func toggle() {
        guard player.currentItem != nil else { return }
        if playing { player.pause() } else {
            if time >= length - 0.2 { seek(0) }
            player.playImmediately(atRate: rate)
        }
        playing.toggle()
    }

    func setRate(_ value: Float) { rate = value; if playing { player.rate = value } }

    func seek(_ seconds: Double) {
        previous = nil
        time = min(max(0, seconds), length)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func pauseForBackground() { player.pause(); playing = false }

    @objc private func tick() {
        guard let output else { return }
        if !dragging { time = player.currentTime().seconds }
        if playing && time >= length - 0.05 { playing = false }
        let now = CACurrentMediaTime()
        if now - counted >= 1 {
            if playing && processor != nil { info = "\(Int((Double(shown) / (now - counted)).rounded())) fps on screen, \(detail), AI \(Int(took * 1000)) ms" }
            shown = 0; counted = now
        }
        let at = output.itemTime(forHostTime: now)
        var stamp = CMTime.zero
        guard output.hasNewPixelBuffer(forItemTime: at),
              let buffer = output.copyPixelBuffer(forItemTime: at, itemTimeForDisplay: &stamp) else { return }
        let last = previous
        previous = (buffer, stamp)
        let cool = ![.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        if busy { return }
        guard live, cool, playing, let processor, let pool, let last else { show(buffer); return }
        let gap = stamp.seconds - last.time.seconds
        guard gap > 0.02, gap < 0.1 else { show(buffer); return }
        var middle: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &middle)
        let half = CMTime(seconds: last.time.seconds + gap / 2, preferredTimescale: 600000)
        guard let middle,
              let current = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: stamp),
              let before = VTFrameProcessorFrame(buffer: last.buffer, presentationTimeStamp: last.time),
              let target = VTFrameProcessorFrame(buffer: middle, presentationTimeStamp: half),
              let parameters = VTLowLatencyFrameInterpolationParameters(sourceFrame: current, previousFrame: before,
                  interpolationPhase: [0.5], destinationFrames: [target])
        else { show(buffer); return }
        busy = true
        Task {
            let started = CACurrentMediaTime()
            do {
                try await processor.process(parameters: parameters)
                took = CACurrentMediaTime() - started
                show(middle)
                // AI me laga time wait se ghata do
                try await Task.sleep(for: .seconds(max(0.004, gap / Double(rate) / 2 - took / 2)))
            } catch { info = "Smoothing failed: \(error.localizedDescription)" }
            show(buffer)
            busy = false
        }
    }

    private func show(_ buffer: CVPixelBuffer) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = surface.video.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
        shown += 1
    }
}

extension LiveEngine: AVPlayerItemLegibleOutputPushDelegate {
    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                   nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map { $0.string }.joined(separator: "\n")
        MainActor.assumeIsolated { line = subtitle < 0 ? "" : text }
    }
}

struct LiveView: View {
    @StateObject private var engine = LiveEngine()
    @Environment(\.scenePhase) private var phase
    @State private var picking = false
    @State private var mkv = false
    @State private var fill = false
    @State private var controls = true
    @State private var wide = false
    @State private var touched = 0
    @State private var photo: PhotosPickerItem?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Surface(view: engine.surface).ignoresSafeArea()
            HStack(spacing: 0) {
                zone(-10)
                zone(10)
            }
            VStack {
                Spacer()
                Text(engine.line).font(.headline).multilineTextAlignment(.center)
                    .foregroundStyle(.white).shadow(color: .black, radius: 3)
                    .padding(.horizontal).padding(.bottom, controls ? 170 : 30)
            }.allowsHitTesting(false)
            if controls || !engine.playing { panel }
        }
        .environment(\.colorScheme, .dark)
        .tint(.orange)
        .toolbar(controls || !engine.playing ? .visible : .hidden, for: .tabBar)
        .statusBarHidden(!controls && engine.playing)
        // 4 second baad controls chhup jate hain
        .task(id: "\(touched) \(engine.playing) \(controls)") {
            guard controls, engine.playing else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && !engine.dragging { controls = false }
        }
        .onChange(of: phase) { if phase == .background { engine.pauseForBackground() } }
        .onDisappear { if wide { rotate() }; UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: engine.playing) { UIApplication.shared.isIdleTimerDisabled = engine.playing }
        .onChange(of: photo) {
            Task {
                do {
                    if let url = try await photo?.loadTransferable(type: Movie.self)?.url { await engine.open(url) }
                } catch { engine.info = error.localizedDescription }
            }
        }
        .fullScreenCover(isPresented: $mkv) { MKVView() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.movie, .video, .audiovisualContent]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            let copy = URL.temporaryDirectory.appending(path: "live." + url.pathExtension)
            try? FileManager.default.removeItem(at: copy)
            do {
                try FileManager.default.copyItem(at: url, to: copy)
                Task { await engine.open(copy) }
            } catch { engine.info = error.localizedDescription }
            if access { url.stopAccessingSecurityScopedResource() }
        }
    }

    var panel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                Button { picking = true } label: { Image(systemName: "folder") }
                Button("MKV") { engine.pauseForBackground(); mkv = true }
                PhotosPicker(selection: $photo, matching: .videos) { Image(systemName: "photo.on.rectangle") }
                Spacer()
                Toggle("Live 60", isOn: $engine.live).fixedSize()
                Menu {
                    if engine.audios.isEmpty { Text("No audio track") }
                    ForEach(Array(engine.audios.enumerated()), id: \.offset) { index, name in
                        Button { engine.chooseAudio(index); touched += 1 } label: {
                            if index == engine.audio { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                } label: { Image(systemName: "waveform") }
                Menu {
                    if engine.subtitles.isEmpty { Text("No subtitles in this file") }
                    Button("Off") { engine.chooseSubtitle(-1); touched += 1 }
                    ForEach(Array(engine.subtitles.enumerated()), id: \.offset) { index, name in
                        Button { engine.chooseSubtitle(index); touched += 1 } label: {
                            if index == engine.subtitle { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                } label: { Image(systemName: "captions.bubble") }
                Button { rotate() } label: { Image(systemName: "rotate.right") }
            }.font(.title3).padding(12).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            Spacer()
            VStack(spacing: 8) {
                Text(engine.info).font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { engine.time }, set: { engine.time = $0 }), in: 0...max(engine.length, 0.1)) { editing in
                    engine.dragging = editing
                    if !editing { engine.seek(engine.time); touched += 1 }
                }
                HStack {
                    Text(clock(engine.time)); Spacer(); Text(clock(engine.length))
                }.font(.caption.monospacedDigit())
                HStack {
                    Menu {
                        ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { value in
                            Button("\(value, specifier: "%g")x") { engine.setRate(Float(value)) }
                        }
                    } label: { Image(systemName: "speedometer") }
                    Spacer()
                    Button { engine.seek(engine.time - 10); touched += 1 } label: { Image(systemName: "gobackward.10") }
                    Spacer()
                    Button { engine.toggle() } label: {
                        Image(systemName: engine.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 56))
                    }
                    Spacer()
                    Button { engine.seek(engine.time + 10); touched += 1 } label: { Image(systemName: "goforward.10") }
                    Spacer()
                    Button {
                        fill.toggle(); touched += 1
                        engine.surface.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
                    } label: { Image(systemName: "aspectratio") }
                }.font(.title2)
            }.padding(12).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        }.padding()
    }

    // Double tap: 10s skip, dabaye rakhein: 2x
    func zone(_ skip: Double) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count: 2) { engine.seek(engine.time + skip) }
            .onTapGesture { controls.toggle(); touched += 1 }
            .onLongPressGesture(minimumDuration: 0.5, perform: {
                if engine.playing { engine.player.rate = 2 }
            }, onPressingChanged: { pressing in
                if !pressing && engine.playing { engine.player.rate = engine.rate }
            })
    }

    func rotate() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        wide.toggle(); touched += 1
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: wide ? .landscapeRight : .portrait))
    }

    func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(seconds) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
