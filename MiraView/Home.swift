import SwiftUI

struct HomeView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @ObservedObject var channels: ChannelStore
    @ObservedObject var reserves: ReserveCenter
    let channelName: (Int64) -> String?
    let openSettings: () -> Void
    let onPlayChannel: (Int64) -> Void

    @State private var recent: [EPGRecordedItem] = []
    @State private var recentError: String?
    @State private var playback: VideoPlayback?
    @State private var selection: ProgramSelection?

    private var epgClient: EPGStationClient? {
        epgstationURL.normalizedBaseURL.map { EPGStationClient(baseURL: $0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if mirakurunURL.normalizedBaseURL == nil && epgstationURL.normalizedBaseURL == nil {
                        MessageView(icon: "antenna.radiowaves.left.and.right",
                                    title: "サーバーが未設定です",
                                    detail: "右上の歯車から、MirakurunとEPGStationのアドレスを設定してください。")
                            .frame(maxWidth: .infinity)
                    }
                    liveSections
                    reserveSection
                    recentSection
                }
                .padding(.vertical)
            }
            .refreshable { await refresh(force: true) }
            .navigationTitle("ホーム")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { SettingsButton(action: openSettings) }
            }
        }
        .task(id: epgstationURL) {
            await refresh(force: false)
        }
        .onAppear {
            // 他のタブから戻ってきたとき、番組が切り替わっていれば放送中の情報を取り直す
            Task { await channels.refreshNowPlayingIfStale() }
        }
        .sheet(item: $selection) { selection in
            ProgramDetailView(program: selection.program, channel: selection.channel,
                              reserves: reserves, onPlay: onPlayChannel)
        }
        .fullScreenCover(item: $playback) { playback in
            VideoPlayerView(playback: playback)
        }
    }

    private func refresh(force: Bool) async {
        async let live: Void = refreshLive(force: force)
        async let reserve: Void = reserves.reload()
        async let videos: Void = loadRecent()
        await live
        await reserve
        await videos
    }

    private func refreshLive(force: Bool) async {
        if force {
            await channels.refreshNowPlaying()
        } else {
            await channels.refreshNowPlayingIfStale()
        }
    }

    private func loadRecent() async {
        guard let client = epgClient else {
            recent = []
            return
        }
        do {
            recent = try await client.recorded(offset: 0, limit: 10, keyword: nil).items
            recentError = nil
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
            recentError = error.readableDescription
        }
    }

    // MARK: 放送中

    @ViewBuilder
    private var liveSections: some View {
        if mirakurunURL.normalizedBaseURL != nil {
            if channels.services.isEmpty {
                sectionHeader("放送中")
                Group {
                    if let error = channels.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal)
            } else {
                ForEach(channels.sections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("放送中・\(section.title)")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(section.services) { service in
                                    Button {
                                        onPlayChannel(service.id)
                                    } label: {
                                        LiveCard(service: service, program: channels.nowPrograms[service.id])
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
            }
        }
    }

    // MARK: 録画中・次の予約

    private var upcoming: [EPGReserveItem] {
        let now = Date()
        return reserves.items
            .filter { $0.endDate > now && !$0.isSkip }
            .sorted { $0.startAt < $1.startAt }
            .prefix(5)
            .map { $0 }
    }

    @ViewBuilder
    private var reserveSection: some View {
        if epgstationURL.normalizedBaseURL != nil {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("録画中・次の予約")
                VStack(spacing: 0) {
                    if upcoming.isEmpty {
                        Text(reserves.isLoading ? "読み込み中…" : (reserves.errorMessage ?? "予約はありません"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, item in
                        Button {
                            open(item)
                        } label: {
                            HStack {
                                Text(GuideFormat.day.string(from: item.startDate))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 64, alignment: .leading)
                                ReserveRow(item: item, channelName: channelName(item.channelId))
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        if index < upcoming.count - 1 {
                            Divider().padding(.leading)
                        }
                    }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
        }
    }

    private func open(_ item: EPGReserveItem) {
        let channel = EPGChannel(id: item.channelId, serviceId: 0, networkId: 0,
                                 name: channelName(item.channelId) ?? item.channelType ?? "",
                                 remoteControlKeyId: nil, channelType: item.channelType ?? "", type: 1)
        selection = ProgramSelection(program: item.asProgram, channel: channel)
    }

    // MARK: 最近の録画

    @ViewBuilder
    private var recentSection: some View {
        if epgstationURL.normalizedBaseURL != nil {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("最近の録画")
                if recent.isEmpty {
                    Text(recentError ?? "録画はありません")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(recent) { item in
                                Button {
                                    play(item)
                                } label: {
                                    RecordedCard(item: item, client: epgClient,
                                                 channelName: channelName(item.channelId))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private func play(_ item: EPGRecordedItem) {
        guard let client = epgClient, let file = item.defaultFile else { return }
        playback = VideoPlayback(url: client.videoURL(file.id), title: item.name, duration: item.duration)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.bold))
            .padding(.horizontal)
    }
}

// MARK: - Cards

struct LiveCard: View {
    let service: MirakurunService
    let program: MirakurunProgram?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let key = service.remoteControlKeyId {
                    Text("\(key)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5))
                }
                Text(service.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(program?.name ?? "番組情報なし")
                .font(.subheadline.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
            if let program {
                TimelineView(.everyMinute) { context in
                    let total = program.endDate.timeIntervalSince(program.startDate)
                    let done = context.date.timeIntervalSince(program.startDate)
                    ProgressView(value: total > 0 ? min(max(done / total, 0), 1) : 0)
                        .tint(.red)
                }
                Text("\(GuideFormat.time.string(from: program.startDate))〜\(GuideFormat.time.string(from: program.endDate))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 200, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct RecordedCard: View {
    let item: EPGRecordedItem
    let client: EPGStationClient?
    let channelName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(url: item.thumbnails.first.flatMap { client?.thumbnailURL($0) })
                .overlay(alignment: .bottomTrailing) {
                    Text(VideoFormat.duration(item.duration))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .padding(5)
                }
                .overlay(alignment: .topLeading) {
                    if item.isRecording {
                        Text("録画中")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.red, in: RoundedRectangle(cornerRadius: 4))
                            .padding(5)
                    }
                }
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
            Text([channelName, VideoFormat.date.string(from: item.startDate)].compactMap { $0 }.joined(separator: " ・ "))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 220, alignment: .leading)
        .contentShape(Rectangle())
    }
}
