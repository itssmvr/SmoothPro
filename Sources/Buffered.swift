import SwiftUI
import AVKit
import PhotosUI

// Video 5-5 second ke tukdon me 60 fps banti hai aur saath-saath chalti hai
struct BufferedView: View {
    @State private var photo: PhotosPickerItem?
    @State private var player = AVQueuePlayer()
    @State private var task: Task<Void, Never>?
    @State private var parts: [URL] = []
    @State private var status = "Choose a video"
    @AppStorage("cool") private var cool = true

    var body: some View {
        VStack(spacing: 16) {
            Text("Smooth Play").font(.title.bold())
            VideoPlayer(player: player)
            Text(status).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            PhotosPicker(selection: $photo, matching: .videos) {
                Text("Choose a video").bold().frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding()
        .onChange(of: photo) { start() }
        .onDisappear { player.pause() }
    }

    func start() {
        task?.cancel()
        player.pause(); player.removeAllItems()
        parts.forEach { try? FileManager.default.removeItem(at: $0) }
        parts = []; status = "Loading..."
        let picked = photo
        task = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer { if !Task.isCancelled { UIApplication.shared.isIdleTimerDisabled = false } }
            do {
                guard let url = try await picked?.loadTransferable(type: Movie.self)?.url else { return }
                let length = try await AVURLAsset(url: url).load(.duration).seconds
                var from = 0.0, count = 0, started = false
                let began = Date()
                status = "Preparing first part..."
                while from < length - 0.05 {
                    var to = min(from + 5, length)
                    if length - to < 0.5 { to = length }
                    let part = try await Resumable.run(url, fps: 60, slow: 1, maxSide: 720, high: false, cool: cool,
                        trim: from...to, progress: { _ in }, hot: { _ in })
                    try Task.checkCancellation()
                    parts.append(part)
                    player.insert(AVPlayerItem(url: part), after: nil)
                    from = to; count += 1
                    // Pehle 2 tukde taiyaar hone par chalu karein
                    if count == 2 || from >= length - 0.05 { started = true }
                    if started && (count <= 2 || player.items().count == 1) { player.play() }
                    let speed = from / Date().timeIntervalSince(began)
                    status = String(format: "Ready %.0fs of %.0fs, speed %.1fx", from, length, speed)
                }
            } catch {
                if !Task.isCancelled { status = "Error: \(error.localizedDescription)" }
            }
        }
    }
}
