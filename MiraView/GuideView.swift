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
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject var guide: GuideStore
    let openSettings: () -> Void
    let onPlay: (Int64) -> Void
    @State private var selection: ProgramSelection?

    var body: some View {
        NavigationStack {
            content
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
                        Button {
                            Task { await reload() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(guide.isLoading)
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { SettingsButton(action: openSettings) }
                }
        }
        .task(id: "\(epgstationURL)|\(days)") {
            await reload()
        }
        .sheet(item: $selection) { selection in
            ProgramDetailView(program: selection.program, channel: selection.channel, guide: guide) { channelId in
                onPlay(channelId)
            }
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
        let schedules = guide.visibleSchedules(showSubchannels: showSubchannels)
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
            GuideGridView(schedules: schedules, states: guide.reserveStates,
                          rangeStart: guide.rangeStart, rangeEnd: guide.rangeEnd) { program, channel in
                selection = ProgramSelection(program: program, channel: channel)
            }
        } else {
            GuideListView(schedules: schedules, states: guide.reserveStates) { program, channel in
                selection = ProgramSelection(program: program, channel: channel)
            }
        }
    }

    private func reload() async {
        guard let url = epgstationURL.normalizedBaseURL else { return }
        await guide.load(baseURL: url, days: days)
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

// MARK: - iPad: channels × time grid

struct GuideGridView: View {
    let schedules: [EPGSchedule]
    let states: [Int64: ReserveState]
    let rangeStart: Date
    let rangeEnd: Date
    let onSelect: (EPGProgram, EPGChannel) -> Void

    private let columnWidth: CGFloat = 170
    private let timeWidth: CGFloat = 44
    private let headerHeight: CGFloat = 36
    private let pointsPerMinute: CGFloat = 3

    private var totalHeight: CGFloat {
        y(for: rangeEnd)
    }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                // チャンネル名（縦スクロールしても上に残る）
                HStack(spacing: 0) {
                    Color.clear.frame(width: timeWidth, height: headerHeight)
                    ForEach(schedules) { schedule in
                        Text(schedule.channel.name)
                            .font(.footnote.weight(.bold))
                            .lineLimit(1)
                            .frame(width: columnWidth, height: headerHeight)
                            .background(Color(.secondarySystemBackground))
                            .overlay(alignment: .trailing) { Divider() }
                    }
                }
                Divider()
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        timeColumn
                        ForEach(schedules) { schedule in
                            column(schedule)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        TimelineView(.everyMinute) { context in
                            nowLine(context.date)
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func y(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(rangeStart) / 60) * pointsPerMinute
    }

    private var timeColumn: some View {
        let hours = max(Int(rangeEnd.timeIntervalSince(rangeStart) / 3600), 0)
        return ZStack(alignment: .topLeading) {
            Color(.secondarySystemBackground)
                .frame(width: timeWidth, height: totalHeight)
            ForEach(0..<hours, id: \.self) { i in
                let date = rangeStart.addingTimeInterval(Double(i) * 3600)
                let hour = Calendar.current.component(.hour, from: date)
                VStack(spacing: 0) {
                    if hour == 4 || i == 0 {
                        Text(GuideFormat.day.string(from: date))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    Text("\(hour)")
                        .font(.headline.monospacedDigit())
                }
                .frame(width: timeWidth, height: 60 * pointsPerMinute, alignment: .top)
                .padding(.top, 4)
                .overlay(alignment: .top) { Divider() }
                .offset(y: CGFloat(i) * 60 * pointsPerMinute)
            }
        }
        .frame(width: timeWidth, height: totalHeight, alignment: .topLeading)
    }

    private func column(_ schedule: EPGSchedule) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: columnWidth, height: totalHeight)
            ForEach(schedule.programs) { program in
                let top = max(y(for: program.startDate), 0)
                let bottom = min(y(for: program.endDate), totalHeight)
                if bottom > top {
                    Button {
                        onSelect(program, schedule.channel)
                    } label: {
                        block(program, height: bottom - top)
                    }
                    .buttonStyle(.plain)
                    .frame(width: columnWidth, height: bottom - top)
                    .offset(y: top)
                }
            }
        }
        .frame(width: columnWidth, height: totalHeight, alignment: .topLeading)
        .overlay(alignment: .trailing) { Divider() }
    }

    private func block(_ program: EPGProgram, height: CGFloat) -> some View {
        let state = states[program.id]
        let broadcasting = program.isBroadcasting()
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(GuideFormat.time.string(from: program.startDate))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if height > 40 {
                    ProgramBadges(program: program, state: state)
                }
            }
            Text(program.name)
                .font(.caption.weight(.semibold))
                .lineLimit(height > 80 ? 4 : 2)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background(state: state, broadcasting: broadcasting))
        .overlay(Rectangle().stroke(Color(.separator), lineWidth: 0.5))
        .overlay {
            if state == .reserved || state == .conflict {
                Rectangle().stroke(state == .conflict ? Color.orange : Color.red, lineWidth: 2)
            }
        }
        .clipped()
        .contentShape(Rectangle())
    }

    private func background(state: ReserveState?, broadcasting: Bool) -> Color {
        if state == .reserved { return Color.red.opacity(0.12) }
        if state == .conflict { return Color.orange.opacity(0.15) }
        if broadcasting { return Color.green.opacity(0.10) }
        return Color(.systemBackground)
    }

    private func nowLine(_ now: Date) -> some View {
        let lineY = y(for: now)
        return Rectangle()
            .fill(Color.red)
            .frame(height: 2)
            .frame(maxWidth: .infinity)
            .offset(y: lineY)
            .opacity(lineY >= 0 && lineY <= totalHeight ? 1 : 0)
    }
}

// MARK: - Program detail

struct ProgramDetailView: View {
    let program: EPGProgram
    let channel: EPGChannel
    @ObservedObject var guide: GuideStore
    let onPlay: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reserving = false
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
                        ProgramBadges(program: program, state: guide.reserveStates[program.id])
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
        let state = guide.reserveStates[program.id]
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
        } else if state == .reserved || state == .conflict {
            Label(state == .conflict ? "予約済み（他の予約と重複しています）" : "予約済み",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(state == .conflict ? .orange : .red)
        } else if program.startDate > Date() {
            Button {
                Task { await reserve() }
            } label: {
                if reserving {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("予約する", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(reserving)
        }
    }

    private func reserve() async {
        reserving = true
        defer { reserving = false }
        do {
            try await guide.reserve(program)
            message = "予約しました。"
        } catch {
            message = "予約できませんでした：\(error.localizedDescription)"
        }
    }
}
