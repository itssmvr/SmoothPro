import SwiftUI
import VLCKitSPM

// VLC engine wala player: MKV, AVI jaisi files ke liye (Live 60 isme nahi)
@MainActor final class MKVModel: ObservableObject {
    let screen = UIView()
    let player = VLCMediaPlayer()
    @Published var position = 0.0
    @Published var clock = "0:00"
    @Published var playing = false
    var dragging = false
    private var opened: URL?

    func open(_ url: URL) {
        close()
        if url.startAccessingSecurityScopedResource() { opened = url }
        player.drawable = screen
        player.media = VLCMedia(url: url)
        player.play()
        playing = true
    }

    func close() {
        player.stop()
        opened?.stopAccessingSecurityScopedResource()
        opened = nil; playing = false
    }

    func toggle() {
        guard player.media != nil else { return }
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    func refresh() {
        guard !dragging else { return }
        position = Double(player.position)
        let total = Int(player.time.intValue) / 1000
        clock = String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct VLCScreen: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct MKVView: View {
    @StateObject private var model = MKVModel()
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var wide = false
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                Button { model.close(); if wide { rotate() }; dismiss() } label: { Image(systemName: "xmark") }
                Spacer()
                Button { picking = true } label: { Image(systemName: "folder") }
                Menu { tracks(model.player.audioTrackNames, model.player.audioTrackIndexes, model.player.currentAudioTrackIndex) {
                    model.player.currentAudioTrackIndex = $0 } } label: { Image(systemName: "waveform") }
                Menu { tracks(model.player.videoSubTitlesNames, model.player.videoSubTitlesIndexes, model.player.currentVideoSubTitleIndex) {
                    model.player.currentVideoSubTitleIndex = $0 } } label: { Image(systemName: "captions.bubble") }
                Button { rotate() } label: { Image(systemName: "rotate.right") }
            }.font(.title3)
            VLCScreen(view: model.screen)
            Slider(value: $model.position, in: 0...1) { editing in
                model.dragging = editing
                if !editing { model.player.position = .init(model.position) }
            }
            HStack(spacing: 40) {
                Button { model.player.jumpBackward(10) } label: { Image(systemName: "gobackward.10") }
                Button { model.toggle() } label: {
                    Image(systemName: model.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 52))
                }
                Button { model.player.jumpForward(10) } label: { Image(systemName: "goforward.10") }
            }.font(.title2)
            Text(model.clock).font(.caption.monospacedDigit())
        }
        .padding()
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .tint(.orange)
        .onReceive(timer) { _ in model.refresh() }
        .onDisappear { model.close() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { model.open(url) }
        }
    }

    @ViewBuilder func tracks(_ names: [Any], _ ids: [Any], _ current: Int32, choose: @escaping (Int32) -> Void) -> some View {
        let list = zip(ids.compactMap { ($0 as? NSNumber)?.int32Value }, names.compactMap { $0 as? String }).map { (id: $0.0, name: $0.1) }
        if list.isEmpty { Text("Nothing available") }
        ForEach(list, id: \.id) { track in
            Button { choose(track.id) } label: {
                if track.id == current { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
            }
        }
    }

    func rotate() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        wide.toggle()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: wide ? .landscapeRight : .portrait))
    }
}
