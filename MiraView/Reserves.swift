import SwiftUI

// MARK: - Store

/// EPGStation の予約を一か所で持つ。番組表の予約マーク、録画予約タブ、番組詳細のボタンはすべてここを見る
@MainActor
final class ReserveCenter: ObservableObject {
    @Published private(set) var items: [EPGReserveItem] = []
    @Published private(set) var entries: [Int64: ReserveEntry] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private var client: EPGStationClient?

    var states: [Int64: ReserveState] { entries.mapValues(\.state) }

    func configure(baseURL: URL?) {
        client = baseURL.map { EPGStationClient(baseURL: $0) }
        if client == nil {
            items = []
            entries = [:]
        }
    }

    func reload() async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await client.reserves()
            items = fetched.sorted { $0.startAt < $1.startAt }
            entries = Self.entries(from: items)
            errorMessage = nil
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled { return }
            errorMessage = error.readableDescription
        }
    }

    func reserve(_ program: EPGProgram) async throws {
        guard let client else { return }
        try await client.addReserve(programId: program.id)
        await reload()
    }

    func cancel(_ entry: ReserveEntry) async throws {
        guard let client else { return }
        try await client.cancelReserve(reserveId: entry.reserveId)
        await reload()
    }

    func unskip(_ entry: ReserveEntry) async throws {
        guard let client else { return }
        try await client.unskipReserve(reserveId: entry.reserveId)
        await reload()
    }

    private static func entries(from items: [EPGReserveItem]) -> [Int64: ReserveEntry] {
        var result: [Int64: ReserveEntry] = [:]
        for item in items {
            let entry = ReserveEntry(reserveId: item.id, ruleId: item.ruleId, state: item.state)
            // 同じ番組を複数のルールが予約している場合（isOverlap）は、実際に録画する方を優先する
            if let existing = result[item.programKey], item.isOverlap, existing.state != .skipped {
                continue
            }
            result[item.programKey] = entry
        }
        return result
    }
}

extension ReserveEntry {
    init(item: EPGReserveItem) {
        self.init(reserveId: item.id, ruleId: item.ruleId, state: item.state)
    }
}

// MARK: - Tab

enum ReserveFilter: String, CaseIterable, Identifiable {
    case all, conflict, skipped
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "すべて"
        case .conflict: return "重複"
        case .skipped: return "除外"
        }
    }
}

struct ReservesView: View {
    @AppStorage(AppSettings.epgstationURLKey) private var epgstationURL = ""
    @ObservedObject var reserves: ReserveCenter
    let channelName: (Int64) -> String?
    let openSettings: () -> Void
    let onPlay: (Int64) -> Void
    @State private var filter: ReserveFilter = .all
    @State private var selection: ProgramSelection?
    @State private var pendingCancel: EPGReserveItem?
    @State private var actionMessage: String?

    private struct DayGroup: Identifiable {
        let id: Date
        let title: String
        let items: [EPGReserveItem]
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("録画予約")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if reserves.isLoading {
                            ProgressView()
                        } else {
                            Button {
                                Task { await reserves.reload() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { SettingsButton(action: openSettings) }
                }
        }
        .task {
            await reserves.reload()
        }
        .sheet(item: $selection) { selection in
            ProgramDetailView(program: selection.program, channel: selection.channel,
                              reserves: reserves, onPlay: onPlay)
        }
        .confirmationDialog(pendingCancel.map(cancelMessage) ?? "",
                            isPresented: Binding(get: { pendingCancel != nil },
                                                 set: { if !$0 { pendingCancel = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingCancel) { item in
            Button(item.ruleId != nil ? "この回を録画しない" : "予約を取り消す", role: .destructive) {
                Task { await perform { try await reserves.cancel(ReserveEntry(item: item)) } }
            }
        }
        .alert("操作できませんでした",
               isPresented: Binding(get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if epgstationURL.normalizedBaseURL == nil {
            MessageView(icon: "record.circle",
                        title: "EPGStationが未設定です",
                        detail: "右上の歯車から、EPGStationのアドレスを設定してください。")
        } else if reserves.isLoading && reserves.items.isEmpty {
            ProgressView("予約を取得中…")
        } else if let error = reserves.errorMessage, reserves.items.isEmpty {
            MessageView(icon: "exclamationmark.triangle",
                        title: "EPGStationに接続できませんでした",
                        detail: error) {
                Task { await reserves.reload() }
            }
        } else {
            let groups = dayGroups(filtered)
            List {
                Section {
                    Picker("表示", selection: $filter) {
                        ForEach(ReserveFilter.allCases) { f in
                            Text(label(for: f)).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if groups.isEmpty {
                    Section {
                        Text(filter == .all ? "予約はありません" : "該当する予約はありません")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            Button {
                                open(item)
                            } label: {
                                ReserveRow(item: item, channelName: channelName(item.channelId))
                            }
                            .foregroundStyle(.primary)
                            .swipeActions(edge: .trailing) {
                                swipeButtons(item)
                            }
                        }
                    }
                }
            }
            .refreshable { await reserves.reload() }
        }
    }

    private var filtered: [EPGReserveItem] {
        switch filter {
        case .all: return reserves.items
        case .conflict: return reserves.items.filter(\.isConflict)
        case .skipped: return reserves.items.filter(\.isSkip)
        }
    }

    private func label(for filter: ReserveFilter) -> String {
        let count: Int
        switch filter {
        case .all: count = reserves.items.count
        case .conflict: count = reserves.items.filter(\.isConflict).count
        case .skipped: count = reserves.items.filter(\.isSkip).count
        }
        return "\(filter.label) \(count)"
    }

    @ViewBuilder
    private func swipeButtons(_ item: EPGReserveItem) -> some View {
        if item.startDate > Date() {
            if item.isSkip {
                Button {
                    Task { await perform { try await reserves.unskip(ReserveEntry(item: item)) } }
                } label: {
                    Label("除外を解除", systemImage: "arrow.uturn.backward")
                }
                .tint(.blue)
            } else {
                Button(role: .destructive) {
                    pendingCancel = item
                } label: {
                    Label(item.ruleId != nil ? "除外" : "取り消し", systemImage: "xmark")
                }
            }
        }
    }

    private func cancelMessage(_ item: EPGReserveItem) -> String {
        item.ruleId != nil
            ? "「\(item.name)」はルール予約です。この回だけ除外し、ルール自体は残します。"
            : "「\(item.name)」の予約を取り消します。"
    }

    private func perform(_ operation: () async throws -> Void) async {
        do {
            try await operation()
        } catch {
            actionMessage = error.readableDescription
        }
    }

    private func open(_ item: EPGReserveItem) {
        let channel = EPGChannel(id: item.channelId, serviceId: 0, networkId: 0,
                                 name: channelName(item.channelId) ?? item.channelType ?? "",
                                 remoteControlKeyId: nil, channelType: item.channelType ?? "", type: 1)
        selection = ProgramSelection(program: item.asProgram, channel: channel)
    }

    private func dayGroups(_ items: [EPGReserveItem]) -> [DayGroup] {
        let grouped = Dictionary(grouping: items) { GuideStore.broadcastDayStart($0.startDate) }
        return grouped.keys.sorted().map { day in
            DayGroup(id: day, title: GuideFormat.day.string(from: day), items: grouped[day] ?? [])
        }
    }
}

struct ReserveRow: View {
    let item: EPGReserveItem
    let channelName: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(GuideFormat.time.string(from: item.startDate))
                    .font(.subheadline.monospacedDigit())
                Text(GuideFormat.time.string(from: item.endDate))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .foregroundStyle(item.isSkip ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text(channelName ?? item.channelType ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.startDate <= Date() && Date() < item.endDate {
                        tag("録画中", .red)
                    }
                    if item.isConflict { tag("重複", .orange) }
                    if item.isSkip { tag("除外", .gray) }
                    if item.ruleId != nil { tag("ルール", .blue) }
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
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
