import SwiftUI
import UIKit
import MobileVLCKit

// MARK: - VLC wrapper

final class VLCPlayerController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let mediaPlayer: VLCMediaPlayer
    @Published var isBuffering = true
    @Published var errorMessage: String?

    override init() {
        // 放送は1080iなのでインターレース解除を有効にする
        mediaPlayer = VLCMediaPlayer(options: ["--deinterlace=1", "--deinterlace-mode=yadif2x"])
        super.init()
        mediaPlayer.delegate = self
    }

    func play(url: URL) {
        if mediaPlayer.isPlaying { mediaPlayer.stop() }
        let media = VLCMedia(url: url)
        // ライブなのでバッファは短め（ミリ秒）。映像が途切れるなら増やす
        media.addOptions(["network-caching": 300])
        mediaPlayer.media = media
        isBuffering = true
        errorMessage = nil
        mediaPlayer.play()
    }

    func stop() {
        mediaPlayer.stop()
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = mediaPlayer.state
        DispatchQueue.main.async {
            switch state {
            case .error:
                self.isBuffering = false
                self.errorMessage = "再生できませんでした"
            case .ended, .stopped:
                self.isBuffering = false
            default:
                break
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        // 再生時刻が進み始めたら映像が出ている
        if isBuffering {
            DispatchQueue.main.async { self.isBuffering = false }
        }
    }
}

struct VLCVideoView: UIViewRepresentable {
    let controller: VLCPlayerController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        // タップやスワイプは上に重ねたSwiftUIの層で受け取る
        view.isUserInteractionEnabled = false
        controller.mediaPlayer.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Player screen

struct PlayerView: View {
    @ObservedObject var store: ChannelStore
    let client: MirakurunClient

    @StateObject private var player = VLCPlayerController()
    @State private var index: Int
    @State private var showOverlay = true
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(store: ChannelStore, client: MirakurunClient, startIndex: Int) {
        self.store = store
        self.client = client
        _index = State(initialValue: startIndex)
    }

    private var services: [MirakurunService] { store.visibleServices }

    private var current: MirakurunService? {
        services.indices.contains(index) ? services[index] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoView(controller: player)
                .ignoresSafeArea()

            if player.isBuffering {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.5)
            }

            if let message = player.errorMessage {
                Text(message)
                    .foregroundStyle(.white)
                    .padding()
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            // タップで表示切り替え、上下スワイプでチャンネル切り替え
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation { showOverlay.toggle() }
                    if showOverlay { scheduleHide() }
                }
                .gesture(
                    DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            // 上スワイプで次、下スワイプで前のチャンネル
                            if value.translation.height < -60 {
                                change(by: +1)
                            } else if value.translation.height > 60 {
                                change(by: -1)
                            }
                        }
                )

            if showOverlay {
                overlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showOverlay)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            play()
        }
        .onDisappear {
            hideTask?.cancel()
            player.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var overlay: some View {
        VStack {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let current {
                        Text("\(current.channelType) \(current.remoteControlKeyId.map(String.init) ?? "")  \(current.name)")
                            .font(.title3.weight(.bold))
                        Text(store.nowPlaying[current.id] ?? "")
                            .font(.subheadline)
                            .lineLimit(2)
                    }
                }
                .foregroundStyle(.white)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title)
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .padding()
            .background(
                LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )

            Spacer()

            HStack(spacing: 40) {
                Button { change(by: -1) } label: {
                    Image(systemName: "chevron.down.circle.fill")
                }
                Button { change(by: +1) } label: {
                    Image(systemName: "chevron.up.circle.fill")
                }
            }
            .font(.system(size: 44))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.bottom, 24)
        }
    }

    private func play() {
        guard let current else { return }
        player.play(url: client.streamURL(for: current))
        withAnimation { showOverlay = true }
        scheduleHide()
    }

    private func change(by delta: Int) {
        guard !services.isEmpty else { return }
        index = (index + delta + services.count) % services.count
        play()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled {
                withAnimation { showOverlay = false }
            }
        }
    }
}
