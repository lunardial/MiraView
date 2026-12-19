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
        mediaPlayer = VLCMediaPlayer(options: DeinterlaceMode.current.vlcOptions)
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
    @State private var showPanel = false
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

            // torne 風の操作：
            // タップで情報の表示切り替え、左スワイプで前／右スワイプで次のチャンネル、
            // 上スワイプでチャンネルパネル（放送中の番組一覧）を出し、下スワイプで閉じる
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
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > abs(dy) {
                                // iOS の慣習どおり、右→左で次、左→右で前のチャンネル
                                if dx < -60 { change(by: +1) } else if dx > 60 { change(by: -1) }
                            } else if dy < -60 {
                                setPanel(true)
                            } else if dy > 60 {
                                // パネルが出ていれば閉じる。出ていなければ視聴を終えて元の画面に戻る
                                if showPanel { setPanel(false) } else { dismiss() }
                            }
                        }
                )

            if showOverlay {
                overlay
                    .transition(.opacity)
            }

            if showPanel {
                channelPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .statusBarHidden(!showOverlay)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            play()
        }
        .task {
            // 視聴中は5秒ごとに、放送が終わった局の次の番組を取り直す（パネルと上の番組名に反映）
            while !Task.isCancelled {
                await store.refreshEndedPrograms()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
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

            if !showPanel {
                HStack(spacing: 40) {
                    Button { change(by: -1) } label: {
                        Image(systemName: "chevron.left.circle.fill")
                    }
                    Button { change(by: +1) } label: {
                        Image(systemName: "chevron.right.circle.fill")
                    }
                }
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.bottom, 24)
            }
        }
    }

    // MARK: チャンネルパネル

    private var channelPanel: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("放送中")
                        .font(.headline)
                    Spacer()
                    Button { setPanel(false) } label: {
                        Image(systemName: "chevron.down")
                            .font(.headline)
                            .frame(width: 44, height: 32)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(Array(services.enumerated()), id: \.element.id) { i, service in
                                Button {
                                    index = i
                                    play()
                                } label: {
                                    PanelCard(service: service, program: store.nowPrograms[service.id],
                                              logoURL: store.logoURL(for: service),
                                              selected: i == index)
                                }
                                .buttonStyle(.plain)
                                .id(service.id)
                            }
                        }
                        .padding(.horizontal)
                    }
                    // 横スクロールは縦にも広がろうとするので、高さを中身の分に固定する（パネルを下端に置くため）
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear {
                        proxy.scrollTo(current?.id, anchor: .center)
                    }
                    .onChange(of: index) { _, _ in
                        withAnimation { proxy.scrollTo(current?.id, anchor: .center) }
                    }
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 12)
            // 映像を暗くしすぎないよう、パネルの裏だけに薄い影を敷く
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
            // パネルの上で下にスワイプしても閉じる
            .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                    if value.translation.height > 60 && abs(value.translation.height) > abs(value.translation.width) {
                        setPanel(false)
                    }
                }
            )
        }
        // 画面の下端に寄せる
        .ignoresSafeArea(.container, edges: .bottom)
        .environment(\.colorScheme, .dark)
    }

    private func setPanel(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.25)) {
            showPanel = visible
            // パネルを出すときは上の情報表示（暗い帯）を消して、映像を見やすくする
            if visible { showOverlay = false }
        }
        if visible {
            Task { await store.refreshNowPlayingIfStale() }
        }
    }

    private func play() {
        guard let current else { return }
        player.play(url: client.streamURL(for: current))
        // パネルから選んだときは、パネルの番組名で分かるので上の情報表示は出さない
        guard !showPanel else { return }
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

// MARK: - チャンネルパネルのカード（torne 風）
// 上段：ロゴと放送局名の細い枠。下段：番組名と時間の枠で、残り時間を下からの色の帯で表す

struct PanelCard: View {
    let service: MirakurunService
    let program: MirakurunProgram?
    var logoURL: URL? = nil
    var selected = false

    private let width: CGFloat = 210
    private let bodyHeight: CGFloat = 92
    private let pink = Color(red: 0.86, green: 0.25, blue: 0.62)

    var body: some View {
        VStack(spacing: 4) {
            // 放送局
            HStack(spacing: 6) {
                ChannelLogo(url: logoURL, service: service, width: 40, height: 22)
                Text(service.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(white: 0.15))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: width, height: 32)
            .background(Color(white: 0.96), in: RoundedRectangle(cornerRadius: 6))

            // 番組（残り時間の帯つき）
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let remaining = remainingFraction(at: context.date)
                ZStack(alignment: .bottom) {
                    Color.white
                    // 残り時間ぶんだけ下から色を塗る（番組の終わりに近づくほど低くなる）
                    Rectangle()
                        .fill(selected ? Color(red: 0.55, green: 0.80, blue: 0.97)
                                       : Color(red: 0.86, green: 0.93, blue: 0.45))
                        .frame(height: bodyHeight * remaining)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(program?.name ?? "番組情報なし")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(white: 0.1))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 0)
                        if let program {
                            HStack {
                                Text("\(GuideFormat.time.string(from: program.startDate))〜\(GuideFormat.time.string(from: program.endDate))")
                                Spacer(minLength: 4)
                                Text(remainingText(program, at: context.date))
                            }
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(Color(white: 0.2))
                        }
                    }
                    .padding(8)
                }
                .frame(width: width, height: bodyHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(3)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9).stroke(pink, lineWidth: 3)
            }
        }
        .contentShape(Rectangle())
    }

    private func remainingFraction(at now: Date) -> CGFloat {
        guard let program else { return 0 }
        let total = program.endDate.timeIntervalSince(program.startDate)
        guard total > 0 else { return 0 }
        return CGFloat(min(max(program.endDate.timeIntervalSince(now) / total, 0), 1))
    }

    private func remainingText(_ program: MirakurunProgram, at now: Date) -> String {
        let minutes = Int(ceil(program.endDate.timeIntervalSince(now) / 60))
        return minutes > 0 ? "あと\(minutes)分" : "まもなく終了"
    }
}
