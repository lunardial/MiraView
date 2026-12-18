import SwiftUI
import UIKit
import MobileVLCKit

// 録画再生用のプレイヤー（シーク・早送り・巻き戻しあり）

final class VODPlayerController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let mediaPlayer: VLCMediaPlayer
    @Published var isBuffering = true
    @Published var isPlaying = false
    @Published var currentTime: Double = 0      // 秒
    @Published var length: Double = 0           // 秒（分かるまでは番組の長さを使う）
    @Published var errorMessage: String?

    init(fallbackLength: Double) {
        mediaPlayer = VLCMediaPlayer(options: ["--deinterlace=1", "--deinterlace-mode=yadif2x"])
        length = fallbackLength
        super.init()
        mediaPlayer.delegate = self
    }

    func open(url: URL) {
        let media = VLCMedia(url: url)
        media.addOptions(["network-caching": 1000])
        mediaPlayer.media = media
        isBuffering = true
        mediaPlayer.play()
        startPolling()
    }

    func togglePlay() {
        if mediaPlayer.isPlaying {
            mediaPlayer.pause()
            isPlaying = false
        } else {
            mediaPlayer.play()
            isPlaying = true
        }
    }

    func jump(by seconds: Int32) {
        if seconds >= 0 {
            mediaPlayer.jumpForward(seconds)
        } else {
            mediaPlayer.jumpBackward(-seconds)
        }
    }

    func seek(toFraction fraction: Double) {
        mediaPlayer.position = Float(min(max(fraction, 0), 1))
        currentTime = fraction * length
    }

    deinit {
        timer?.invalidate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        mediaPlayer.stop()
    }

    // VLC の「再生時刻が変わった」通知は1秒に何十回も来ることがあり、そのたびに画面を描き直すと
    // 操作を受け付けなくなる。代わりに0.5秒ごとに状態を読みに行き、変わったときだけ画面に反映する
    private var timer: Timer?
    private var lengthKnown = false

    private func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        let milliseconds = mediaPlayer.time.intValue
        let time = Double(milliseconds) / 1000
        if abs(time - currentTime) >= 0.25 { currentTime = time }
        let playing = mediaPlayer.isPlaying
        if playing != isPlaying { isPlaying = playing }
        if milliseconds > 0 && isBuffering { isBuffering = false }
        if !lengthKnown, let mediaLength = mediaPlayer.media?.length.intValue, mediaLength > 0 {
            length = Double(mediaLength) / 1000
            lengthKnown = true
        }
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
                self.isPlaying = false
            default:
                break
            }
        }
    }
}

struct VODVideoView: UIViewRepresentable {
    let controller: VODPlayerController

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        // タップは上に重ねたSwiftUIの層で受け取る（VLCが中に作る部品にタップを取られないように）
        view.isUserInteractionEnabled = false
        controller.mediaPlayer.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct VideoPlayerView: View {
    let playback: VideoPlayback
    @StateObject private var player: VODPlayerController
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @Environment(\.dismiss) private var dismiss

    init(playback: VideoPlayback) {
        self.playback = playback
        _player = StateObject(wrappedValue: VODPlayerController(fallbackLength: playback.duration))
    }

    private var fraction: Double {
        player.length > 0 ? min(player.currentTime / player.length, 1) : 0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VODVideoView(controller: player)
                .ignoresSafeArea()

            if player.isBuffering {
                ProgressView().tint(.white).scaleEffect(1.5)
            }
            if let message = player.errorMessage {
                Text(message)
                    .foregroundStyle(.white)
                    .padding()
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            // 画面のどこをタップしても操作ボタンの表示・非表示を切り替える
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation { showControls.toggle() }
                    if showControls { scheduleHide() }
                }

            if showControls {
                controls.transition(.opacity)
            }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            player.open(url: playback.url)
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            player.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var controls: some View {
        VStack {
            HStack(alignment: .top) {
                Text(playback.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Spacer()
                Button { dismiss() } label: {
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

            HStack(spacing: 48) {
                Button { player.jump(by: -10); scheduleHide() } label: {
                    Image(systemName: "gobackward.10")
                }
                Button { player.togglePlay(); scheduleHide() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 52))
                }
                Button { player.jump(by: 30); scheduleHide() } label: {
                    Image(systemName: "goforward.30")
                }
            }
            .font(.system(size: 36))
            .foregroundStyle(.white)

            Spacer()

            VStack(spacing: 4) {
                Slider(value: Binding(get: { scrubbing ? scrubValue : fraction },
                                      set: { scrubValue = $0 }),
                       in: 0...1,
                       onEditingChanged: { editing in
                    scrubbing = editing
                    if editing {
                        hideTask?.cancel()
                    } else {
                        player.seek(toFraction: scrubValue)
                        scheduleHide()
                    }
                })
                .tint(.white)
                HStack {
                    Text(VideoFormat.clock((scrubbing ? scrubValue : fraction) * player.length))
                    Spacer()
                    Text("-" + VideoFormat.clock(max(player.length - (scrubbing ? scrubValue : fraction) * player.length, 0)))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
            }
            .padding()
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && !scrubbing && player.isPlaying {
                withAnimation { showControls = false }
            }
        }
    }
}
