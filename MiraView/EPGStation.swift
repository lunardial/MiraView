import Foundation

// MARK: - Models (EPGStation API v2)

struct EPGChannel: Decodable, Identifiable, Hashable {
    let id: Int64              // Mirakurun のサービスIDと同じ
    let serviceId: Int
    let networkId: Int
    let name: String
    let remoteControlKeyId: Int?
    let channelType: String    // "GR" / "BS" / "CS" / "SKY" / "BS4K"
    let type: Int?
}

struct EPGProgram: Decodable, Identifiable, Hashable {
    let id: Int64
    let channelId: Int64
    let startAt: Int64         // ミリ秒
    let endAt: Int64           // ミリ秒
    let name: String
    let description: String?
    let extended: String?
    let genre1: Int?

    var startDate: Date { Date(timeIntervalSince1970: Double(startAt) / 1000) }
    var endDate: Date { Date(timeIntervalSince1970: Double(endAt) / 1000) }

    func isBroadcasting(at now: Date = Date()) -> Bool {
        startDate <= now && now < endDate
    }
}

struct EPGSchedule: Decodable, Identifiable {
    let channel: EPGChannel
    var programs: [EPGProgram]
    var id: Int64 { channel.id }
}

struct EPGReserveListItem: Decodable {
    let reserveId: Int
    let programId: Int64?
    let ruleId: Int?
}

struct EPGReserveLists: Decodable {
    let normal: [EPGReserveListItem]
    let conflicts: [EPGReserveListItem]
    let skips: [EPGReserveListItem]
    let overlaps: [EPGReserveListItem]
}

enum ReserveState {
    case reserved, conflict, skipped
}

struct ReserveEntry {
    let reserveId: Int
    let ruleId: Int?
    let state: ReserveState

    var isRuleReserve: Bool { ruleId != nil }
}

enum EPGStationError: LocalizedError {
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .http(let code, let message):
            return "EPGStationがエラーを返しました（HTTP \(code)）" + (message.map { "：\($0)" } ?? "")
        }
    }
}

// MARK: - Client

struct EPGStationClient {
    let baseURL: URL

    func version() async throws -> String {
        struct Version: Decodable { let version: String }
        let data = try await send(path: "api/version")
        return try JSONDecoder().decode(Version.self, from: data).version
    }

    func schedules(from start: Date, to end: Date) async throws -> [EPGSchedule] {
        let data = try await send(path: "api/schedules", query: [
            "startAt": String(start.milliseconds),
            "endAt": String(end.milliseconds),
            "isHalfWidth": "true",
            "GR": "true",
            "BS": "true",
            "CS": "true",
            "SKY": "false",
        ])
        return try JSONDecoder().decode([EPGSchedule].self, from: data)
    }

    func reserveLists(from start: Date, to end: Date) async throws -> EPGReserveLists {
        let data = try await send(path: "api/reserves/lists", query: [
            "startAt": String(start.milliseconds),
            "endAt": String(end.milliseconds),
        ])
        return try JSONDecoder().decode(EPGReserveLists.self, from: data)
    }

    /// 番組IDを指定して手動予約する（保存先やエンコードはEPGStationの既定値）
    func addReserve(programId: Int64) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "programId": programId,
            "allowEndLack": false,
        ])
        _ = try await send(path: "api/reserves", method: "POST", body: body)
    }

    /// 予約を取り消す。ルール予約の場合は削除されず「除外」になる
    func cancelReserve(reserveId: Int) async throws {
        _ = try await send(path: "api/reserves/\(reserveId)", method: "DELETE")
    }

    /// ルール予約の「除外」を解除して、録画する状態に戻す
    func unskipReserve(reserveId: Int) async throws {
        _ = try await send(path: "api/reserves/\(reserveId)/skip", method: "DELETE")
    }

    private func send(path: String, query: [String: String] = [:],
                      method: String = "GET", body: Data? = nil) async throws -> Data {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: comps.url!)
        request.httpMethod = method
        request.timeoutInterval = 20
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            struct ErrorBody: Decodable { let message: String? }
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message
            throw EPGStationError.http(http.statusCode, message)
        }
        return data
    }
}

extension Date {
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

// MARK: - Store

@MainActor
final class GuideStore: ObservableObject {
    @Published private(set) var schedules: [EPGSchedule] = []
    /// 「サブチャンネルを表示」設定を反映済みの一覧（画面はこちらを使う）
    @Published private(set) var visible: [EPGSchedule] = []
    @Published private(set) var reserveStates: [Int64: ReserveState] = [:]
    @Published private(set) var reserveEntries: [Int64: ReserveEntry] = [:]
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published private(set) var rangeStart = Date()
    @Published private(set) var rangeEnd = Date()
    private(set) var client: EPGStationClient?
    private var showSubchannels = false

    /// 最初に取ってすぐ表示する範囲（残りは裏で取って追加する）
    private let firstChunk: TimeInterval = 6 * 3600

    func setShowSubchannels(_ value: Bool) {
        guard value != showSubchannels else { return }
        showSubchannels = value
        updateVisible()
    }

    func load(baseURL: URL, days: Int) async {
        let client = EPGStationClient(baseURL: baseURL)
        self.client = client
        let now = Date()
        let start = Self.hourFloor(now)
        let end = Self.broadcastDayStart(now).addingTimeInterval(Double(max(days, 1)) * 86_400)
        let firstEnd = min(start.addingTimeInterval(firstChunk), end)

        isLoading = true
        isLoadingMore = false
        errorMessage = nil

        async let fetchedLists = client.reserveLists(from: start, to: end)

        // 1) 直近6時間ぶんを取って、すぐに表示する
        do {
            let first = try await client.schedules(from: start, to: firstEnd)
            if Task.isCancelled { return }
            rangeStart = start
            rangeEnd = end
            schedules = Self.sorted(first.filter { ($0.channel.type ?? 1) == 1 })  // TVサービスのみ
            updateVisible()
        } catch {
            if Task.isCancelled { return }
            schedules = []
            updateVisible()
            errorMessage = error.localizedDescription
            isLoading = false
            return
        }
        isLoading = false

        if let lists = try? await fetchedLists, !Task.isCancelled {
            applyReserves(lists)
        }

        // 2) 残りの期間を裏で取って追加する
        guard firstEnd < end else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let rest = try? await client.schedules(from: firstEnd, to: end), !Task.isCancelled else { return }
        merge(rest)
    }

    private func merge(_ more: [EPGSchedule]) {
        var byChannel = Dictionary(uniqueKeysWithValues: schedules.map { ($0.channel.id, $0) })
        for schedule in more where (schedule.channel.type ?? 1) == 1 {
            if var existing = byChannel[schedule.channel.id] {
                let known = Set(existing.programs.map(\.id))
                existing.programs.append(contentsOf: schedule.programs.filter { !known.contains($0.id) })
                existing.programs.sort { $0.startAt < $1.startAt }
                byChannel[schedule.channel.id] = existing
            } else {
                byChannel[schedule.channel.id] = schedule
            }
        }
        schedules = Self.sorted(Array(byChannel.values))
        updateVisible()
    }

    private func updateVisible() {
        if showSubchannels {
            visible = schedules
        } else {
            let keep = Subchannel.mainIds(schedules, type: { $0.channel.channelType },
                                          networkId: { $0.channel.networkId },
                                          serviceId: { $0.channel.serviceId },
                                          id: { $0.channel.id })
            visible = schedules.filter { keep.contains($0.channel.id) }
        }
    }

    private static func sorted(_ schedules: [EPGSchedule]) -> [EPGSchedule] {
        schedules.sorted {
            Subchannel.order(type: $0.channel.channelType, remoteKey: $0.channel.remoteControlKeyId,
                             serviceId: $0.channel.serviceId)
            < Subchannel.order(type: $1.channel.channelType, remoteKey: $1.channel.remoteControlKeyId,
                               serviceId: $1.channel.serviceId)
        }
    }

    func refreshReserves() async {
        guard let client else { return }
        if let lists = try? await client.reserveLists(from: rangeStart, to: rangeEnd) {
            applyReserves(lists)
        }
    }

    func reserve(_ program: EPGProgram) async throws {
        guard let client else { return }
        try await client.addReserve(programId: program.id)
        await refreshReserves()
    }

    func cancelReserve(_ program: EPGProgram) async throws {
        guard let client, let entry = reserveEntries[program.id] else { return }
        try await client.cancelReserve(reserveId: entry.reserveId)
        await refreshReserves()
    }

    func unskipReserve(_ program: EPGProgram) async throws {
        guard let client, let entry = reserveEntries[program.id] else { return }
        try await client.unskipReserve(reserveId: entry.reserveId)
        await refreshReserves()
    }

    private func applyReserves(_ lists: EPGReserveLists) {
        var entries: [Int64: ReserveEntry] = [:]
        func add(_ items: [EPGReserveListItem], _ state: ReserveState) {
            for item in items {
                guard let id = item.programId else { continue }
                entries[id] = ReserveEntry(reserveId: item.reserveId, ruleId: item.ruleId, state: state)
            }
        }
        // 後に書いたものが優先（重複・除外の表示を通常予約より優先する）
        add(lists.normal, .reserved)
        add(lists.overlaps, .reserved)
        add(lists.skips, .skipped)
        add(lists.conflicts, .conflict)
        reserveEntries = entries
        reserveStates = entries.mapValues(\.state)
    }

    /// 現在時刻の「時」の頭（例: 21:37 → 21:00）
    static func hourFloor(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
    }

    /// テレビの「放送日」の始まり（朝4時）。深夜0〜4時は前日扱い
    static func broadcastDayStart(_ date: Date) -> Date {
        let cal = Calendar.current
        let shifted = date.addingTimeInterval(-4 * 3600)
        let day = cal.startOfDay(for: shifted)
        return cal.date(byAdding: .hour, value: 4, to: day) ?? day
    }
}
