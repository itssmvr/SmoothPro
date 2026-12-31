import SwiftUI
import PhotosUI
import AVKit
import Photos
import UniformTypeIdentifiers
import ffmpegkit

@main struct SmoothClipApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                ContentView().tabItem { Label("Home", systemImage: "house.fill") }
                LiveView().tabItem { Label("Player", systemImage: "play.rectangle.fill") }
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape.fill") }
            }.tint(Theme.violet).preferredColorScheme(.dark)
        }
    }
}

struct SettingsView: View {
    @AppStorage("cool") private var cool = true
    var body: some View {
        NavigationStack {
            Form {
                Section(footer: Text("Adds short breaks to reduce heat. Conversion takes longer.")) {
                    Toggle("Cool mode", isOn: $cool)
                }
            }.scrollContentBackground(.hidden).background(Theme.ink).navigationTitle("Settings")
        }
    }
}

struct Movie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { file in
            let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
            try FileManager.default.copyItem(at: file.file, to: copy)
            return Movie(url: copy)
        }
    }
}

struct ContentView: View {
    @State private var item: PhotosPickerItem?
    @State private var input: URL?
    @State private var output: URL?
    @State private var player = AVPlayer()
    @State private var fps = 60
    @State private var slow = 1
    @State private var length = 0.0
    @State private var from = 0.0
    @State private var to = 0.0
    @State private var usedFrom = 0.0
    @State private var usedSlow = 1
    @State private var smooth = false
    @State private var progress = 0.0
    @State private var began = Date()
    @State private var task: Task<Void, Never>?
    @State private var hot = false
    @State private var message = ""
    @State private var maxSide = 1080
    @State private var high = false
    @State private var sourceFPS = 0.0
    @State private var size = CGSize.zero
    @State private var files = false
    @State private var isMKV = false
    @State private var preparing: Task<Void, Never>?
    @State private var stage = ""
    @State private var loading: Double?
    @State private var stageBegan = Date()
    @State private var sourceBytes: Int64 = 0
    @State private var doneBytes: Int64 = 0
    @State private var doneShare = 0.0
    @State private var startShare = 0.0
    @State private var startLoad = 0.0
    @State private var restored = false
    @State private var pausedAt: Date?
    @State private var pauses = 0
    @Environment(\.scenePhase) private var phase
    @AppStorage("cool") private var cool = true
    var busy: Bool { task != nil || preparing != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SmoothClip").font(.system(size: 34, weight: .bold, design: .rounded))
                        Text("Turn choppy clips into fluid motion").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Waves(width: 44)
                }.padding(.bottom, 8)
                if input != nil {
                    VideoPlayer(player: player).frame(height: 380)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                    if output != nil {
                        Picker("Compare", selection: $smooth) {
                            Text("Before").tag(false); Text("After").tag(true)
                        }.pickerStyle(.segmented)
                    }
                } else {
                    VStack(spacing: 28) {
                        Waves(width: 150)
                        VStack(spacing: 6) {
                            Text("Add a video to start").font(.title3.bold())
                            Text("MP4, MOV or MKV").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 28))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Theme.line))
                }
                PhotosPicker(selection: $item, matching: .videos) {
                    Text(input == nil ? "Choose a video" : "Change video").bold().frame(maxWidth: .infinity)
                }.buttonStyle(FlowButton()).disabled(busy)
                Button("Choose from Files") { files = true }.buttonStyle(FlowButton(primary: false)).disabled(busy)
                if preparing != nil {
                    card {
                        if let loading { FlowBar(value: loading) } else { ProgressView() }
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(loadStatus).multilineTextAlignment(.center).monospacedDigit()
                        }
                        Button("Cancel", role: .destructive) { preparing?.cancel(); FFmpegKit.cancel() }
                    }
                }
                if input != nil { editor }
                Text(message).foregroundStyle(.secondary)
            }.padding()
        }
        .controlSize(.large)
        .background(Theme.ink.ignoresSafeArea())
        .onChange(of: item) { load() }
        .onAppear { restore() }
        // Background me bita time ginti me nahi
        .onChange(of: phase) {
            if phase == .background { pausedAt = Date(); pauses += 1 }
            else if phase == .active, let paused = pausedAt {
                let gap = Date().timeIntervalSince(paused)
                began += gap; stageBegan += gap; pausedAt = nil
            }
        }
        .onChange(of: smooth) { compare() }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, UTType(filenameExtension: "mkv") ?? .data]) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
    }

    @ViewBuilder var editor: some View {
        let seconds = max(0, to - from)
        let outSeconds = seconds * Double(slow)
        let short = min(size.width, size.height)
        let scale = short > 0 ? min(1, Double(maxSide) / short) : 1
        let outFPS = fps == 0 ? sourceFPS * 2 / Double(slow) : Double(fps)
        card {
            row("", "Before", "After")
            row("Frame rate", "\(Int(sourceFPS.rounded())) fps", "\(Int(outFPS.rounded())) fps")
            row("Size", Transfer.size(sourceBytes), output.map { Transfer.size(Transfer.bytes($0)) } ?? "-")
            row("Duration", String(format: "%.1fs", length), String(format: "%.1fs", outSeconds))
            row("Frames", "\(Int(length * sourceFPS))", "\(Int(outSeconds * outFPS))")
            row("Resolution", "\(Int(size.width))×\(Int(size.height))", "\(Int(size.width * scale))×\(Int(size.height * scale))")
        }
        card {
            chips("Mode", [("Smooth", 1), ("Slow 2x", 2), ("Slow 4x", 4)], $slow)
            chips("Frame rate", [("60 fps", 60), ("120 fps", 120), ("2x frames", 0)], $fps)
            chips("Max resolution", [("480p", 480), ("720p", 720), ("1080p", 1080), ("4K", 2160)], $maxSide)
            chips("Quality", [("Standard", false), ("High", true)], $high)
            Text(String(format: "Trim: %.1fs to %.1fs", from, to))
            Slider(value: $from, in: 0...max(length, 0.1))
            Slider(value: $to, in: 0...max(length, 0.1))
        }.disabled(busy)
        if busy {
            card {
                FlowBar(value: progress)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(status).multilineTextAlignment(.center).monospacedDigit()
                }
                Button("Cancel", role: .destructive) { task?.cancel(); FFmpegKit.cancel() }
                Text("Background me ruk jayega, app kholne par wahi se chalega").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Button { convert() } label: {
                Text(slow == 1 ? "Make it smooth" : "Make slow motion").bold().frame(maxWidth: .infinity)
            }.buttonStyle(FlowButton()).disabled(to - from < 0.2)
            if output != nil {
                Button("Save to Photos") { save() }.buttonStyle(FlowButton(primary: false))
                if isMKV, let output { ShareLink("Save / Share", item: output).frame(maxWidth: .infinity) }
            }
        }
    }

    func row(_ name: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Text(before).frame(maxWidth: .infinity)
            Text(after).foregroundStyle(Theme.violet).bold().frame(maxWidth: .infinity)
        }.font(.subheadline)
    }

    func chips<T: Hashable>(_ title: String, _ options: [(String, T)], _ selection: Binding<T>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            HStack {
                ForEach(options, id: \.1) { option in
                    let on = selection.wrappedValue == option.1
                    Button { selection.wrappedValue = option.1 } label: {
                        Text(option.0).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(on ? Theme.ink : Color.white)
                            .background(on ? AnyShapeStyle(Theme.flow) : AnyShapeStyle(Theme.surface), in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 14, content: content).padding()
            .frame(maxWidth: .infinity)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(Theme.line))
    }

    var status: String {
        let passed = Date().timeIntervalSince(began)
        var text = "\(Transfer.time(passed)) elapsed"
        if hot { text += "\nPhone is hot, waiting to cool down..." }
        else if progress - startShare > 0.03 { text += " · about \(Transfer.time(passed / (progress - startShare) * (1 - progress))) left" }
        if doneShare > 0 {
            text += "\nVideo size: \(Transfer.size(doneBytes)) done, about \(Transfer.size(Int64(Double(doneBytes) / doneShare))) total"
        }
        return text
    }

    var loadStatus: String {
        let total = sourceBytes > 0 ? " · \(Transfer.size(sourceBytes))" : ""
        var text = "\(stage)\(total)\n\(Transfer.time(Date().timeIntervalSince(began))) elapsed"
        if let loading, loading - startLoad > 0.03 {
            let passed = Date().timeIntervalSince(stageBegan)
            text += " · about \(Transfer.time(passed / (loading - startLoad) * (1 - loading))) left"
        }
        return text
    }

    func clean(_ url: URL?) { if let url { try? FileManager.default.removeItem(at: url) } }

    func show(_ url: URL) { player.replaceCurrentItem(with: AVPlayerItem(url: url)) }

    // Before aur After me same scene par rahein
    func compare() {
        guard let input, let output else { return }
        let now = player.currentTime().seconds
        let target = smooth ? (now - usedFrom) * Double(usedSlow) : now / Double(usedSlow) + usedFrom
        show(smooth ? output : input)
        player.seek(to: CMTime(seconds: max(0, target), preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func prepare(_ work: @escaping @MainActor () async throws -> Void) {
        player.pause()
        message = ""; stage = "Loading"; loading = nil; sourceBytes = 0; began = Date(); stageBegan = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        preparing = Task {
            do { try await work() }
            catch { message = Task.isCancelled ? "Cancelled" : "Error: \(error.localizedDescription)" }
            preparing = nil
            UIApplication.shared.isIdleTimerDisabled = task != nil
        }
    }

    // Naya video chuna: purana kaam hatao
    func forget() {
        clean(output); input = nil; output = nil; smooth = false
        Job.remove()
    }

    // Photos se
    func load() {
        guard let item else { return }
        forget()
        prepare {
            let box = PickResult()
            let transfer = item.loadTransferable(type: Movie.self) { result in
                Task { @MainActor in box.value = result }
            }
            while box.value == nil {
                if Task.isCancelled { transfer.cancel(); throw CancellationError() }
                loading = transfer.fractionCompleted
                try await Task.sleep(for: .milliseconds(200))
            }
            guard let url = try box.value?.get()?.url else { return }
            let job = Job(source: UUID().uuidString + ".mov", mkv: false, ready: true)
            try FileManager.default.moveItem(at: url, to: job.url)
            job.save()
            sourceBytes = Transfer.bytes(job.url)
            isMKV = false
            await open(job.url, note: loadedNote())
        }
    }

    // Files se
    func importFile(_ url: URL) {
        forget()
        let access = url.startAccessingSecurityScopedResource()
        let ext = url.pathExtension.lowercased()
        let job = Job(source: UUID().uuidString + "." + ext, mkv: ext == "mkv", bookmark: try? url.bookmarkData())
        job.save()
        prepare {
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try await finish(job, original: url)
        }
    }

    // Copy (adhoori ho to aage se), phir MKV ho to MP4
    func finish(_ start: Job, original: URL?) async throws {
        var job = start
        do {
            if let original {
                sourceBytes = Transfer.bytes(original)
                startLoad = sourceBytes > 0 ? Double(Transfer.bytes(job.url)) / Double(sourceBytes) : 0
                stage = "Loading"; loading = startLoad; stageBegan = Date()
                try await Transfer.copy(original, to: job.url) { value in Task { @MainActor in loading = value } }
                job.bookmark = nil
                job.save()
            }
            if sourceBytes == 0 { sourceBytes = Transfer.bytes(job.url) }
            if job.mkv && !job.ready {
                stage = "Opening MKV"; startLoad = 0; loading = 0; stageBegan = Date()
                var playable: URL?
                while playable == nil {
                    let before = pauses
                    do {
                        playable = try await MKVConverter.makePlayable(job.url, work: Job.folder,
                            resumed: { value in Task { @MainActor in startLoad = value; loading = value } },
                            progress: { value in Task { @MainActor in loading = value } })
                    } catch {
                        // Background ki wajah se ruka ho to dobara
                        try Task.checkCancellation()
                        if pauses == before { throw error }
                        while UIApplication.shared.applicationState != .active { try await Task.sleep(for: .seconds(1)) }
                    }
                }
                try Task.checkCancellation()
                let source = job.url
                job.source = UUID().uuidString + ".mp4"
                try FileManager.default.moveItem(at: playable!, to: job.url)
                clean(source)
            }
            job.ready = true
            job.save()
            isMKV = job.mkv
            await open(job.url, note: loadedNote())
        } catch {
            Job.remove()
            throw error
        }
    }

    // App dobara khuli: adhoora kaam wapas
    func restore() {
        guard !restored else { return }
        restored = true
        guard let job = Job.load() else { return Job.remove() }
        let original: URL? = job.bookmark.flatMap { data in
            var stale = false
            return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
        }
        // Copy adhoori hai par asli file nahi mili
        if job.bookmark != nil && original == nil { return Job.remove() }
        if original == nil && !FileManager.default.fileExists(atPath: job.url.path) { return Job.remove() }
        prepare {
            let access = original?.startAccessingSecurityScopedResource() ?? false
            defer { if access { original?.stopAccessingSecurityScopedResource() } }
            if job.ready {
                sourceBytes = Transfer.bytes(job.url)
                isMKV = job.mkv
                await open(job.url, note: "")
                if let saved = job.convert, input != nil {
                    fps = saved.fps; slow = saved.slow; maxSide = saved.maxSide; high = saved.high
                    from = saved.from; to = saved.to
                    preparing = nil
                    convert()
                }
            } else {
                try await finish(job, original: original)
            }
        }
    }

    func loadedNote() -> String {
        "Loaded in \(Transfer.time(Date().timeIntervalSince(began))) · \(Transfer.size(sourceBytes))"
    }

    func open(_ url: URL, note: String) async {
        message = ""
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return }
            let (natural, turn, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let shown = natural.applying(turn)
            size = CGSize(width: abs(shown.width), height: abs(shown.height))
            sourceFPS = Double(rate)
            length = try await asset.load(.duration).seconds
            from = 0; to = length; input = url
            show(url)
            message = note
        } catch { message = error.localizedDescription }
    }

    func convert() {
        guard let input else { return }
        player.pause(); smooth = false; show(input)
        clean(output); output = nil
        progress = 0; doneBytes = 0; doneShare = 0; startShare = 0; hot = false; message = ""; began = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        let start = from, end = to, speed = slow, rate = fps
        let side = maxSide, best = high, breaks = cool, mkv = isMKV
        // Settings badli hon to purane tukde bekaar
        let settings = Job.Settings(fps: rate, slow: speed, maxSide: side, high: best, from: start, to: end)
        var job = Job.load()
        if job?.convert != settings { Job.remove(prefix: "part-") }
        job?.convert = settings
        job?.save()
        let stored = job
        task = Task {
            var job = stored
            do {
                var result = try await Resumable.run(input, fps: rate, slow: speed, maxSide: side, high: best, cool: breaks, trim: start...end, audio: !mkv,
                    bytes: { count, share in doneBytes = count; doneShare = share },
                    folder: Job.folder, skipped: { startShare = $0 },
                    progress: { value in Task { @MainActor in progress = value } },
                    hot: { value in Task { @MainActor in hot = value } })
                if mkv && speed == 1 {
                    let video = result
                    defer { clean(video) }
                    result = try await MKVConverter.addTracks(to: video, from: input, trim: start...end)
                }
                usedFrom = start; usedSlow = speed
                job?.convert = nil; job?.save(); Job.remove(prefix: "part-")
                output = result; smooth = true
                message = "Done in \(Transfer.time(Date().timeIntervalSince(began))) · \(Transfer.size(Transfer.bytes(result)))"
            } catch {
                message = Task.isCancelled ? "Cancelled" : "Error: \(error.localizedDescription)"
                // Cancel par sab hatao; error par tukde rakho taaki dobara wahi se chale
                job?.convert = nil; job?.save()
                if Task.isCancelled { Job.remove(prefix: "part-") }
            }
            task = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func save() {
        guard let output else { return }
        PHPhotoLibrary.shared().performChanges {
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: output)
        } completionHandler: { ok, error in
            Task { @MainActor in message = ok ? "Saved" : (error?.localizedDescription ?? "Could not save") }
        }
    }
}
