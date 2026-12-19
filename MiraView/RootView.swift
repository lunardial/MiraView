import SwiftUI

struct PlayerSelection: Identifiable {
    let id = UUID()
    let index: Int
}

enum MainTab: Hashable {
    case home, live, video, guide, reserves
}

// MARK: - Tabs

struct MainTabView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @StateObject private var channels = ChannelStore()
    @StateObject private var guide = GuideStore()
    @StateObject private var reserves = ReserveCenter()
    @StateObject private var videos = VideoStore()
    @State private var tab: MainTab = .home
    @State private var showSettings = false
    @State private var playing: PlayerSelection?

    var body: some View {
        TabView(selection: $tab) {
            HomeView(channels: channels, reserves: reserves, channelName: channelName,
                     openSettings: openSettings, onPlayChannel: playChannel)
                .tabItem { Label("ホーム", systemImage: "house") }
                .tag(MainTab.home)

            LiveView(store: channels, openSettings: openSettings, reload: reloadChannels) { index in
                playing = PlayerSelection(index: index)
            }
            .tabItem { Label("テレビ", systemImage: "tv") }
            .tag(MainTab.live)

            VideoView(store: videos, channelName: channelName, openSettings: openSettings)
                .tabItem { Label("ビデオ", systemImage: "film") }
                .tag(MainTab.video)

            GuideView(guide: guide, reserves: reserves, openSettings: openSettings, onPlay: playChannel)
                .tabItem { Label("番組表", systemImage: "calendar") }
                .tag(MainTab.guide)

            ReservesView(reserves: reserves, channelName: channelName,
                         openSettings: openSettings, onPlay: playChannel)
                .tabItem { Label("録画予約", systemImage: "record.circle") }
                .tag(MainTab.reserves)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .fullScreenCover(item: $playing) { selection in
            if let client = channels.client {
                PlayerView(store: channels, client: client, startIndex: selection.index)
            }
        }
        .task(id: mirakurunURL) {
            await reloadChannels()
        }
        .task(id: epgstationURL) {
            reserves.configure(baseURL: epgstationURL.normalizedBaseURL)
            await reserves.reload()
        }
        .onAppear {
            channels.showSubchannels = showSubchannels
            if mirakurunURL.normalizedBaseURL == nil { showSettings = true }
        }
        .onChange(of: showSubchannels) { _, newValue in
            channels.showSubchannels = newValue
        }
    }

    private func channelName(_ id: Int64) -> String? {
        channels.services.first { $0.id == id }?.name
            ?? guide.schedules.first { $0.channel.id == id }?.channel.name
    }

    private func openSettings() {
        showSettings = true
    }

    private func reloadChannels() async {
        guard let url = mirakurunURL.normalizedBaseURL else { return }
        await channels.load(baseURL: url)
    }

    /// 番組表などからチャンネルIDを指定して再生する
    private func playChannel(_ channelId: Int64) {
        if let index = channels.visibleServices.firstIndex(where: { $0.id == channelId }) {
            playing = PlayerSelection(index: index)
        }
        // 番組表も同じ「サブチャンネルを表示」設定で絞り込んでいるので、通常はここで見つかる
    }
}

struct SettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("設定")
    }
}

struct PlaceholderTab: View {
    let title: String
    let icon: String
    let message: String
    let openSettings: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("準備中")
                    .font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { SettingsButton(action: openSettings) }
            }
        }
    }
}

// MARK: - Live

struct LiveView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @ObservedObject var store: ChannelStore
    let openSettings: () -> Void
    let reload: () async -> Void
    let onPlay: (Int) -> Void

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("テレビ")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { SettingsButton(action: openSettings) }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if mirakurunURL.normalizedBaseURL == nil {
            MessageView(icon: "antenna.radiowaves.left.and.right",
                        title: "Mirakurunが未設定です",
                        detail: "右上の歯車から、Mirakurunのアドレスを設定してください。")
        } else if store.isLoading && store.services.isEmpty {
            ProgressView("チャンネルを取得中…")
        } else if let error = store.errorMessage, store.services.isEmpty {
            MessageView(icon: "exclamationmark.triangle",
                        title: "Mirakurunに接続できませんでした",
                        detail: error) {
                Task { await reload() }
            }
        } else {
            List {
                ForEach(store.sections) { section in
                    Section(section.title) {
                        ForEach(section.services) { service in
                            Button {
                                if let index = store.visibleServices.firstIndex(of: service) {
                                    onPlay(index)
                                }
                            } label: {
                                ChannelRow(service: service, program: store.nowPlaying[service.id],
                                           logoURL: store.logoURL(for: service))
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .refreshable { await reload() }
        }
    }
}

struct MessageView: View {
    let icon: String
    let title: String
    let detail: String
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button("再試行", action: retry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }
}

/// 局ロゴ。Mirakurunにロゴがない局や読み込み中は、リモコン番号を出す
struct ChannelLogo: View {
    let url: URL?
    let service: MirakurunService
    var width: CGFloat = 48
    var height: CGFloat = 27

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().interpolation(.high).scaledToFit()
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private var fallback: some View {
        Text(service.remoteControlKeyId.map(String.init) ?? "–")
            .font(.headline.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: width, height: height)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 3))
    }
}

struct ChannelRow: View {
    let service: MirakurunService
    let program: String?
    var logoURL: URL? = nil

    var body: some View {
        HStack(spacing: 12) {
            ChannelLogo(url: logoURL, service: service)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name)
                    .font(.body.weight(.semibold))
                Text(program ?? " ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "play.circle")
                .foregroundStyle(.tint)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @AppStorage(AppSettings.seekIntervalKey) private var seekInterval = 10
    @AppStorage(AppSettings.deinterlaceKey) private var deinterlace = DeinterlaceMode.yadif2x.rawValue
    @Environment(\.dismiss) private var dismiss
    @State private var mirakurunDraft = ""
    @State private var epgstationDraft = ""
    @State private var mirakurunResult: String?
    @State private var epgstationResult: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.10:40772", text: $mirakurunDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("接続テスト") { Task { await testMirakurun() } }
                    if let mirakurunResult {
                        Text(mirakurunResult).font(.footnote)
                    }
                } header: {
                    Text("Mirakurun（テレビ視聴）")
                } footer: {
                    Text("IPアドレスとポートを入力します（http:// は省略できます）。")
                }

                Section {
                    TextField("192.168.1.10:8888", text: $epgstationDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("接続テスト") { Task { await testEPGStation() } }
                    if let epgstationResult {
                        Text(epgstationResult).font(.footnote)
                    }
                } header: {
                    Text("EPGStation（番組表・予約・録画）")
                } footer: {
                    Text("認証なしのEPGStationに対応しています。")
                }

                Section {
                    Picker("インターレース解除", selection: $deinterlace) {
                        ForEach(DeinterlaceMode.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("画質")
                } footer: {
                    Text("放送は1080iなので、表示のためにインターレース解除が必要です。スタッフロールなど細かい文字がちらつく場合は、方式を変えて比べてください。次に再生を始めたときから反映されます。")
                }

                Section {
                    Picker("ダブルタップで移動する秒数", selection: $seekInterval) {
                        ForEach([5, 10, 15, 20, 30, 60], id: \.self) { Text("\($0)秒").tag($0) }
                    }
                } header: {
                    Text("録画の再生")
                } footer: {
                    Text("画面の左半分をダブルタップで戻る、右半分で進む。続けてタップするとさらに移動し、長押しで2倍速になります。")
                }

                Section {
                    Toggle("サブチャンネルを表示", isOn: $showSubchannels)
                } footer: {
                    Text("オフにすると、NHK総合の021と022のような同じ局の2つ目以降のチャンネルを、一覧・番組表・切り替えから外します。")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        mirakurunURL = mirakurunDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        epgstationURL = epgstationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                    .disabled(mirakurunDraft.normalizedBaseURL == nil)
                }
            }
            .onAppear {
                mirakurunDraft = mirakurunURL
                epgstationDraft = epgstationURL
            }
        }
    }

    private func testMirakurun() async {
        guard let url = mirakurunDraft.normalizedBaseURL else {
            mirakurunResult = "アドレスの形式が正しくありません"
            return
        }
        mirakurunResult = "接続中…"
        do {
            let services = try await MirakurunClient(baseURL: url).services()
            let tv = services.filter { $0.type == 1 }.count
            mirakurunResult = "接続できました（TVサービス \(tv) 件）"
        } catch {
            mirakurunResult = "接続できませんでした：\(error.localizedDescription)"
        }
    }

    private func testEPGStation() async {
        guard let url = epgstationDraft.normalizedBaseURL else {
            epgstationResult = "アドレスの形式が正しくありません"
            return
        }
        epgstationResult = "接続中…"
        do {
            let version = try await EPGStationClient(baseURL: url).version()
            epgstationResult = "接続できました（EPGStation \(version)）"
        } catch {
            epgstationResult = "接続できませんでした：\(error.localizedDescription)"
        }
    }
}
