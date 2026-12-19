import SwiftUI
import UIKit
import MobileVLCKit

// 録画再生用のプレイヤー。操作は YouTube アプリに合わせる：
// - タップ：操作ボタンの表示・非表示
// - 左半分／右半分をダブルタップ：戻る／進む（続けてタップするとさらに移動）
// - 長押し：押している間だけ2倍速

final class VODPlayerController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let mediaPlayer: VLCMediaPlayer
    @Published var isBuffering = true
    @Published var isPlaying = false
    @Published var currentTime: Double = 0      // 秒
    @Published var length: Double = 0           // 秒
    @Published var errorMessage: String?

    /// 録画の長さ（EPGStationの番組時間）。TSはVLCが長さや時刻を正確に出せないことがあるので、
    /// 位置（全体の何％か）× この長さ で時刻を計算し、シークも位置で行う
    private let programLength: Double
    private var timer: Timer?
    private var lastSeekAt = Date.distantPast

    init(programLength: Double) {
        mediaPlayer = VLCMediaPlayer(options: DeinterlaceMode.current.vlcOptions)
        self.programLength = programLength
        length = programLength
        super.init()
        mediaPlayer.delegate = self
    }

    deinit {
        timer?.invalidate()
    }

    func open(url: URL) {
        let media = VLCMedia(url: url)
        media.addOptions(["network-caching": 1000])
        mediaPlayer.media = media
        isBuffering = true
        mediaPlayer.play()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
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

    func seek(to seconds: Double) {
        guard length > 0 else { return }
        let target = min(max(seconds, 0), length - 1)
        mediaPlayer.position = Float(target / length)
        currentTime = target
        lastSeekAt = Date()
    }

    func seek(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func setRate(_ rate: Float) {
        mediaPlayer.rate = rate
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        mediaPlayer.stop()
    }

    // VLC の時刻変更通知は1秒に何十回も来るので使わず、0.5秒ごとに読みに行く
    private func tick() {
        if programLength <= 0, let mediaLength = mediaPlayer.media?.length.intValue, mediaLength > 0 {
            length = Double(mediaLength) / 1000
        }
        let position = Double(mediaPlayer.position)
        // シーク直後は位置の反映が遅れるので、少しの間は自分で設定した時刻を表示し続ける
        if Date().timeIntervalSince(lastSeekAt) > 1.5 {
            let time = position * length
            if abs(time - currentTime) >= 0.25 { currentTime = time }
        }
        let playing = mediaPlayer.isPlaying
        if playing != isPlaying { isPlaying = playing }
        if position > 0 && isBuffering { isBuffering = false }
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

private enum TapSide {
    case left, right
}

struct VideoPlayerView: View {
    let playback: VideoPlayback
    @AppStorage(AppSettings.seekIntervalKey) private var seekInterval = 10
    @StateObject private var player: VODPlayerController
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @Environment(\.dismiss) private var dismiss

    // タップ・ダブルタップ・長押しの判定
    @State private var pressStarted = false
    @State private var longPressTask: Task<Void, Never>?
    @State private var boosting = false
    @State private var pendingTap: Task<Void, Never>?
    @State private var pendingTapSide: TapSide?
    @State private var seekSide: TapSide?
    @State private var lastSeekTapAt = Date.distantPast
    @State private var seekTotal = 0
    @State private var indicatorTask: Task<Void, Never>?

    init(playback: VideoPlayback) {
        self.playback = playback
        _player = StateObject(wrappedValue: VODPlayerController(programLength: playback.duration))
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

            gestureLayer

            if showControls {
                controls.transition(.opacity)
            }

            seekIndicator
            if boosting {
                VStack {
                    Label("2倍速", systemImage: "forward.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(.top, 24)
                    Spacer()
                }
                .allowsHitTesting(false)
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
            pendingTap?.cancel()
            longPressTask?.cancel()
            player.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: Gestures

    private var gestureLayer: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            // 指が動いたら長押し（2倍速）ではなくスワイプとして扱う
                            if hypot(value.translation.width, value.translation.height) > 20 {
                                longPressTask?.cancel()
                            }
                            guard !pressStarted else { return }
                            pressStarted = true
                            longPressTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                guard !Task.isCancelled else { return }
                                boosting = true
                                player.setRate(2)
                            }
                        }
                        .onEnded { value in
                            pressStarted = false
                            longPressTask?.cancel()
                            if boosting {
                                boosting = false
                                player.setRate(1)
                                return
                            }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            // 下スワイプで再生を終えて元の画面に戻る
                            if dy > 80 && abs(dy) > abs(dx) {
                                dismiss()
                                return
                            }
                            guard hypot(dx, dy) < 20 else { return }
                            handleTap(at: value.location, width: geo.size.width)
                        }
                )
        }
        .ignoresSafeArea()
    }

    private func handleTap(at location: CGPoint, width: CGFloat) {
        let side: TapSide = location.x < width / 2 ? .left : .right
        let now = Date()

        // 戻る／進むの途中で同じ側をタップ → さらに移動
        if seekSide == side, now.timeIntervalSince(lastSeekTapAt) < 0.8 {
            seek(side)
            return
        }
        // 直前のタップと同じ側をもう一度タップ（ダブルタップ）→ 戻る／進むを始める
        if pendingTap != nil, pendingTapSide == side {
            pendingTap?.cancel()
            pendingTap = nil
            seekTotal = 0
            seek(side)
            return
        }
        // 1回だけのタップ：少し待って2回目が来なければ、操作ボタンの表示を切り替える
        pendingTap?.cancel()
        pendingTapSide = side
        pendingTap = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            pendingTap = nil
            withAnimation { showControls.toggle() }
            if showControls { scheduleHide() }
        }
    }

    private func seek(_ side: TapSide) {
        if seekSide != side { seekTotal = 0 }
        seekSide = side
        lastSeekTapAt = Date()
        seekTotal += seekInterval
        player.seek(by: Double(side == .left ? -seekInterval : seekInterval))

        indicatorTask?.cancel()
        indicatorTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { seekSide = nil }
            seekTotal = 0
        }
    }

    @ViewBuilder
    private var seekIndicator: some View {
        if let side = seekSide {
            HStack {
                if side == .right { Spacer() }
                VStack(spacing: 6) {
                    Image(systemName: side == .left ? "backward.fill" : "forward.fill")
                        .font(.title)
                    Text("\(seekTotal)秒")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(.white)
                .frame(width: 120, height: 120)
                .background(.black.opacity(0.45), in: Circle())
                .padding(.horizontal, 48)
                if side == .left { Spacer() }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: Controls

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
                    .allowsHitTesting(false)
            )

            Spacer()

            Button { player.togglePlay(); scheduleHide() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 96)
                    .background(.black.opacity(0.35), in: Circle())
            }

            Spacer()

            VStack(alignment: .leading, spacing: 4) {
                let shown = (scrubbing ? scrubValue : fraction) * player.length
                Text("\(VideoFormat.clock(shown)) / \(VideoFormat.clock(player.length))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white)
                Slider(value: Binding(get: { scrubbing ? scrubValue : fraction },
                                      set: { scrubValue = $0 }),
                       in: 0...1,
                       onEditingChanged: { editing in
                    scrubbing = editing
                    if editing {
                        scrubValue = fraction
                        hideTask?.cancel()
                    } else {
                        player.seek(to: scrubValue * player.length)
                        scheduleHide()
                    }
                })
                .tint(.red)
            }
            .padding()
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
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
