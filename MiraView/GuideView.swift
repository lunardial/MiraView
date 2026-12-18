import SwiftUI

struct ProgramSelection: Identifiable {
    let program: EPGProgram
    let channel: EPGChannel
    var id: Int64 { program.id }
}

enum GuideFormat {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M/d（E）"
        return f
    }()

    static func range(_ p: EPGProgram) -> String {
        "\(day.string(from: p.startDate)) \(time.string(from: p.startDate))〜\(time.string(from: p.endDate))"
    }
}

// MARK: - Guide tab

struct GuideView: View {
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @AppStorage(AppSettings.guideDaysKey) private var days = 2
    @AppStorage(AppSettings.guideChannelTypeKey) private var channelType = GuideChannelType.all.rawValue
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject var guide: GuideStore
    @ObservedObject var reserves: ReserveCenter
    let openSettings: () -> Void
    let onPlay: (Int64) -> Void
    @State private var selection: ProgramSelection?

    var body: some View {
        NavigationStack {
            content
                .safeAreaInset(edge: .top, spacing: 0) { typePicker }
                .navigationTitle("番組表")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Menu {
                            Picker("表示期間", selection: $days) {
                                Text("今日・明日").tag(2)
                                Text("3日間").tag(3)
                                Text("1週間").tag(7)
                            }
                        } label: {
                            Label(daysLabel, systemImage: "calendar.badge.clock")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if guide.isLoading || guide.isLoadingMore {
                            ProgressView()
                        } else {
                            Button {
                                Task { await reload() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { SettingsButton(action: openSettings) }
                }
        }
        .task(id: "\(epgstationURL)|\(days)") {
            guide.setShowSubchannels(showSubchannels)
            await reload()
        }
        .onChange(of: showSubchannels) { newValue in
            guide.setShowSubchannels(newValue)
        }
        .sheet(item: $selection) { selection in
            ProgramDetailView(program: selection.program, channel: selection.channel,
                              reserves: reserves, onPlay: onPlay)
        }
    }

    /// 番組表に実際にある放送波だけを選択肢に出す
    private var availableTypes: [GuideChannelType] {
        let present = Set(guide.visible.map { $0.channel.channelType })
        return GuideChannelType.allCases.filter { $0 == .all || present.contains($0.rawValue) }
    }

    private var selectedType: GuideChannelType {
        let type = GuideChannelType(rawValue: channelType) ?? .all
        return availableTypes.contains(type) ? type : .all
    }

    @ViewBuilder
    private var typePicker: some View {
        if availableTypes.count > 2 {
            VStack(spacing: 0) {
                Picker("放送波", selection: Binding(get: { selectedType },
                                                  set: { channelType = $0.rawValue })) {
                    ForEach(availableTypes) { type in
                        Text(type.label).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .padding(.horizontal)
                .padding(.vertical, 6)
                Divider()
            }
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private var daysLabel: String {
        switch days {
        case 3: return "3日間"
        case 7: return "1週間"
        default: return "今日・明日"
        }
    }

    @ViewBuilder
    private var content: some View {
        let schedules = selectedType == .all
            ? guide.visible
            : guide.visible.filter { $0.channel.channelType == selectedType.rawValue }
        if epgstationURL.normalizedBaseURL == nil {
            MessageView(icon: "calendar",
                        title: "EPGStationが未設定です",
                        detail: "右上の歯車から、EPGStationのアドレスを設定してください。")
        } else if guide.isLoading && schedules.isEmpty {
            ProgressView("番組表を取得中…")
        } else if let error = guide.errorMessage, schedules.isEmpty {
            MessageView(icon: "exclamationmark.triangle",
                        title: "EPGStationに接続できませんでした",
                        detail: error) {
                Task { await reload() }
            }
        } else if sizeClass == .regular {
            GuideGridView(schedules: schedules, states: reserves.states,
                          rangeStart: guide.rangeStart, rangeEnd: guide.rangeEnd) { program, channel in
                selection = ProgramSelection(program: program, channel: channel)
            }
        } else {
            GuideListView(schedules: schedules, states: reserves.states) { program, channel in
                selection = ProgramSelection(program: program, channel: channel)
            }
        }
    }

    private func reload() async {
        guard let url = epgstationURL.normalizedBaseURL else { return }
        Task { await reserves.reload() }   // 予約マークも最新にする（番組表の取得とは並行）
        await guide.load(baseURL: url, days: days)
    }
}

enum GuideChannelType: String, CaseIterable, Identifiable {
    case gr = "GR"
    case bs = "BS"
    case cs = "CS"
    case all = "ALL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gr: return "地デジ"
        case .bs: return "BS"
        case .cs: return "CS"
        case .all: return "すべて"
        }
    }
}

// MARK: - Badges

struct ProgramBadges: View {
    let program: EPGProgram
    let state: ReserveState?

    var body: some View {
        HStack(spacing: 4) {
            if program.isBroadcasting() {
                badge("放送中", .green)
            }
            if let state {
                switch state {
                case .reserved: badge("予約", .red)
                case .conflict: badge("重複", .orange)
                case .skipped: badge("除外", .gray)
                }
            }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - iPhone: channel → list

struct GuideListView: View {
    let schedules: [EPGSchedule]
    let states: [Int64: ReserveState]
    let onSelect: (EPGProgram, EPGChannel) -> Void
    @State private var selectedChannelId: Int64?

    private struct DayGroup: Identifiable {
        let id: Date
        let title: String
        let programs: [EPGProgram]
    }

    private var current: EPGSchedule? {
        schedules.first { $0.channel.id == selectedChannelId } ?? schedules.first
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(schedules) { schedule in
                            let selected = schedule.channel.id == current?.channel.id
                            Button {
                                selectedChannelId = schedule.channel.id
                            } label: {
                                Text(schedule.channel.name)
                                    .font(.subheadline.weight(selected ? .bold : .regular))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .tint(selected ? Color.accentColor : Color.gray)
                            .id(schedule.channel.id)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .onChange(of: selectedChannelId) { id in
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
            Divider()
            if let schedule = current {
                List {
                    ForEach(dayGroups(schedule.programs)) { group in
                        Section(group.title) {
                            ForEach(group.programs) { program in
                                Button {
                                    onSelect(program, schedule.channel)
                                } label: {
                                    row(program)
                                }
                                .foregroundStyle(.primary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .id(schedule.channel.id)   // チャンネルを変えたら先頭から表示
            } else {
                Spacer()
                Text("番組がありません").foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func row(_ program: EPGProgram) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(GuideFormat.time.string(from: program.startDate))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(program.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                ProgramBadges(program: program, state: states[program.id])
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func dayGroups(_ programs: [EPGProgram]) -> [DayGroup] {
        let grouped = Dictionary(grouping: programs) { GuideStore.broadcastDayStart($0.startDate) }
        return grouped.keys.sorted().map { day in
            DayGroup(id: day,
                     title: GuideFormat.day.string(from: day),
                     programs: (grouped[day] ?? []).sorted { $0.startAt < $1.startAt })
        }
    }
}

// MARK: - Program detail

struct ProgramDetailView: View {
    let program: EPGProgram
    let channel: EPGChannel
    @ObservedObject var reserves: ReserveCenter
    let onPlay: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var confirmingCancel = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(channel.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(program.name)
                        .font(.title3.weight(.bold))
                    HStack {
                        Text(GuideFormat.range(program))
                            .font(.subheadline.monospacedDigit())
                        ProgramBadges(program: program, state: reserves.entries[program.id]?.state)
                    }

                    actions

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let description = program.description, !description.isEmpty {
                        Text(description)
                            .font(.body)
                    }
                    if let extended = program.extended, !extended.isEmpty {
                        Text(extended)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("番組詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var actions: some View {
        let entry = reserves.entries[program.id]
        let isFuture = program.startDate > Date()
        VStack(alignment: .leading, spacing: 10) {
            if program.isBroadcasting() {
                Button {
                    dismiss()
                    // シートが閉じきってから全画面プレイヤーを開く
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        onPlay(channel.id)
                    }
                } label: {
                    Label("視聴する", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            if let entry {
                switch entry.state {
                case .reserved, .conflict:
                    Label(entry.state == .conflict ? "予約済み（他の予約と重複しています）"
                                                   : (entry.isRuleReserve ? "予約済み（ルール予約）" : "予約済み"),
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(entry.state == .conflict ? .orange : .red)
                    if isFuture {
                        actionButton(entry.isRuleReserve ? "この回を録画しない" : "予約を取り消す",
                                     icon: "xmark.circle", role: .destructive) {
                            confirmingCancel = true
                        }
                        .confirmationDialog(entry.isRuleReserve
                                            ? "ルール予約のこの回を除外します。ルール自体は残ります。"
                                            : "この番組の予約を取り消します。",
                                            isPresented: $confirmingCancel,
                                            titleVisibility: .visible) {
                            Button(entry.isRuleReserve ? "この回を録画しない" : "予約を取り消す", role: .destructive) {
                                run(success: entry.isRuleReserve ? "この回を除外しました。" : "予約を取り消しました。",
                                    failure: "取り消せませんでした") {
                                    try await reserves.cancel(entry)
                                }
                            }
                        }
                    }
                case .skipped:
                    Label("除外中（ルール予約の対象ですが、この回は録画しません）", systemImage: "minus.circle")
                        .foregroundStyle(.secondary)
                    if isFuture {
                        actionButton("除外を解除して録画する", icon: "arrow.uturn.backward.circle", role: nil) {
                            run(success: "除外を解除しました。", failure: "解除できませんでした") {
                                try await reserves.unskip(entry)
                            }
                        }
                    }
                }
            } else if isFuture {
                Button {
                    run(success: "予約しました。", failure: "予約できませんでした") {
                        try await reserves.reserve(program)
                    }
                } label: {
                    if working {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label("予約する", systemImage: "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(working)
            }
        }
    }

    private func actionButton(_ title: String, icon: String, role: ButtonRole?,
                              action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            if working {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Label(title, systemImage: icon)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(working)
    }

    private func run(success: String, failure: String, _ operation: @escaping () async throws -> Void) {
        Task {
            working = true
            defer { working = false }
            do {
                try await operation()
                message = success
            } catch {
                message = "\(failure)：\(error.localizedDescription)"
            }
        }
    }
}
