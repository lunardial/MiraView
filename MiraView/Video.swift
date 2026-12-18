import SwiftUI

// MARK: - Store

@MainActor
final class VideoStore: ObservableObject {
    @Published private(set) var items: [EPGRecordedItem] = []
    @Published private(set) var total = 0
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private(set) var client: EPGStationClient?
    private var keyword = ""
    private let pageSize = 30

    var hasMore: Bool { items.count < total }

    func configure(baseURL: URL?) {
        let newClient = baseURL.map { EPGStationClient(baseURL: $0) }
        if newClient?.baseURL != client?.baseURL {
            client = newClient
            items = []
            total = 0
        }
    }

    func reload(keyword: String? = nil) async {
        if let keyword { self.keyword = keyword }
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await client.recorded(offset: 0, limit: pageSize, keyword: self.keyword)
            items = page.items
            total = page.total
            errorMessage = nil
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
            errorMessage = error.readableDescription
        }
    }

    func loadMore() async {
        guard let client, hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await client.recorded(offset: items.count, limit: pageSize, keyword: keyword)
            let known = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !known.contains($0.id) })
            total = page.total
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
            errorMessage = error.readableDescription
        }
    }
}

enum VideoFormat {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy/M/d（E） HH:mm"
        return f
    }()

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60)時間\(minutes % 60)分" : "\(minutes)分"
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(Int(seconds), 0)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Tab

struct VideoPlayback: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let duration: TimeInterval
}

struct VideoView: View {
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @ObservedObject var store: VideoStore
    let channelName: (Int64) -> String?
    let openSettings: () -> Void
    @State private var searchText = ""
    @State private var playback: VideoPlayback?
    @State private var path: [EPGRecordedItem] = []

    var body: some View {
        NavigationStack(path: $path) {
            content
                .searchable(text: $searchText, prompt: "番組名で検索")
                .onSubmit(of: .search) {
                    Task { await store.reload(keyword: searchText) }
                }
                .navigationTitle("ビデオ")
                .navigationDestination(for: EPGRecordedItem.self) { item in
                    RecordedDetailView(item: item, client: store.client,
                                       channelName: channelName(item.channelId)) { file in
                        play(item, file)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) { SettingsButton(action: openSettings) }
                }
        }
        .onChange(of: searchText) { text in
            if text.isEmpty { Task { await store.reload(keyword: "") } }
        }
        .task(id: epgstationURL) {
            store.configure(baseURL: epgstationURL.normalizedBaseURL)
            if store.items.isEmpty { await store.reload() }
        }
        .fullScreenCover(item: $playback) { playback in
            VideoPlayerView(playback: playback)
        }
    }

    @ViewBuilder
    private var content: some View {
        if epgstationURL.normalizedBaseURL == nil {
            MessageView(icon: "film",
                        title: "EPGStationが未設定です",
                        detail: "右上の歯車から、EPGStationのアドレスを設定してください。")
        } else if store.isLoading && store.items.isEmpty {
            ProgressView("録画を取得中…")
        } else if let error = store.errorMessage, store.items.isEmpty {
            MessageView(icon: "exclamationmark.triangle",
                        title: "EPGStationに接続できませんでした",
                        detail: error) {
                Task { await store.reload() }
            }
        } else if store.items.isEmpty {
            MessageView(icon: "film", title: "録画がありません",
                        detail: searchText.isEmpty ? "EPGStationに録画番組がありません。" : "「\(searchText)」に一致する録画はありません。")
        } else {
            List {
                ForEach(store.items) { item in
                    // タップでそのまま再生（元のTSを優先）。長押しで詳細や別のファイル
                    Button {
                        if let file = item.defaultFile { play(item, file) } else { path.append(item) }
                    } label: {
                        RecordedRow(item: item, client: store.client, channelName: channelName(item.channelId))
                    }
                    .foregroundStyle(.primary)
                    .contextMenu {
                        Button {
                            path.append(item)
                        } label: {
                            Label("詳細を見る", systemImage: "info.circle")
                        }
                        ForEach(item.playableFiles) { file in
                            Button {
                                play(item, file)
                            } label: {
                                Label(file.isTS ? "元のTSを再生（\(file.sizeText)）"
                                                : "\(file.name.isEmpty ? "エンコード済み" : file.name)を再生（\(file.sizeText)）",
                                      systemImage: "play")
                            }
                        }
                    }
                    .onAppear {
                        if item.id == store.items.last?.id {
                            Task { await store.loadMore() }
                        }
                    }
                }
                if store.hasMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await store.reload() }
        }
    }

    private func play(_ item: EPGRecordedItem, _ file: EPGVideoFile) {
        guard let client = store.client else { return }
        playback = VideoPlayback(url: client.videoURL(file.id), title: item.name, duration: item.duration)
    }
}

struct Thumbnail: View {
    let url: URL?

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Image(systemName: "film").foregroundStyle(.tertiary)
                    }
                }
            } else {
                Image(systemName: "film").foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct RecordedRow: View {
    let item: EPGRecordedItem
    let client: EPGStationClient?
    let channelName: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: item.thumbnails.first.flatMap { client?.thumbnailURL($0) })
                .frame(width: 112)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(VideoFormat.date.string(from: item.startDate))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text([channelName, VideoFormat.duration(item.duration)].compactMap { $0 }.joined(separator: " ・ "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.isRecording { tag("録画中", .red) }
                    if item.isEncoding { tag("エンコード中", .orange) }
                    if item.isProtected { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - Detail

struct RecordedDetailView: View {
    let item: EPGRecordedItem
    let client: EPGStationClient?
    let channelName: String?
    let onPlay: (EPGVideoFile) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Thumbnail(url: item.thumbnails.first.flatMap { client?.thumbnailURL($0) })
                    .frame(maxWidth: 640)

                Text(item.name)
                    .font(.title3.weight(.bold))
                Text([channelName,
                      VideoFormat.date.string(from: item.startDate),
                      VideoFormat.duration(item.duration)].compactMap { $0 }.joined(separator: " ・ "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if item.playableFiles.isEmpty {
                    Text("再生できるファイルがありません。")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(item.playableFiles.enumerated()), id: \.element.id) { index, file in
                            let label = file.isTS ? "元のTSを再生" : "再生（\(file.name.isEmpty ? "エンコード済み" : file.name)）"
                            if index == 0 {
                                Button { onPlay(file) } label: { fileLabel(label, file) }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button { onPlay(file) } label: { fileLabel(label, file) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                    .controlSize(.large)
                }

                if item.isRecording {
                    Label("録画中の番組です。再生できるのは、その時点までに録画された部分です。",
                          systemImage: "record.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if let description = item.description, !description.isEmpty {
                    Text(description)
                }
                if let extended = item.extended, !extended.isEmpty {
                    Text(extended)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("録画")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fileLabel(_ title: String, _ file: EPGVideoFile) -> some View {
        HStack {
            Image(systemName: "play.fill")
            Text(title)
            Spacer()
            Text(file.sizeText)
                .font(.footnote.monospacedDigit())
                .opacity(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}
