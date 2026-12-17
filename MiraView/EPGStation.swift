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
    let programs: [EPGProgram]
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
    @Published var schedules: [EPGSchedule] = []
    @Published var reserveStates: [Int64: ReserveState] = [:]
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var rangeStart = Date()
    @Published private(set) var rangeEnd = Date()
    private(set) var client: EPGStationClient?

    func load(baseURL: URL, days: Int) async {
        let client = EPGStationClient(baseURL: baseURL)
        self.client = client
        let now = Date()
        let start = Self.hourFloor(now)
        let end = Self.broadcastDayStart(now).addingTimeInterval(Double(max(days, 1)) * 86_400)
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        async let fetchedSchedules = client.schedules(from: start, to: end)
        async let fetchedLists = client.reserveLists(from: start, to: end)
        do {
            let all = try await fetchedSchedules
            schedules = all
                .filter { ($0.channel.type ?? 1) == 1 }   // TVサービスのみ
                .sorted {
                    Subchannel.order(type: $0.channel.channelType, remoteKey: $0.channel.remoteControlKeyId,
                                     serviceId: $0.channel.serviceId)
                    < Subchannel.order(type: $1.channel.channelType, remoteKey: $1.channel.remoteControlKeyId,
                                       serviceId: $1.channel.serviceId)
                }
            rangeStart = start
            rangeEnd = end
        } catch {
            schedules = []
            errorMessage = error.localizedDescription
        }
        if let lists = try? await fetchedLists {
            reserveStates = Self.states(from: lists)
        }
    }

    func refreshReserves() async {
        guard let client else { return }
        if let lists = try? await client.reserveLists(from: rangeStart, to: rangeEnd) {
            reserveStates = Self.states(from: lists)
        }
    }

    func reserve(_ program: EPGProgram) async throws {
        guard let client else { return }
        try await client.addReserve(programId: program.id)
        await refreshReserves()
    }

    func visibleSchedules(showSubchannels: Bool) -> [EPGSchedule] {
        if showSubchannels { return schedules }
        let keep = Subchannel.mainIds(schedules, type: { $0.channel.channelType },
                                      networkId: { $0.channel.networkId },
                                      serviceId: { $0.channel.serviceId },
                                      id: { $0.channel.id })
        return schedules.filter { keep.contains($0.channel.id) }
    }

    private static func states(from lists: EPGReserveLists) -> [Int64: ReserveState] {
        var result: [Int64: ReserveState] = [:]
        for item in lists.normal { if let id = item.programId { result[id] = .reserved } }
        for item in lists.overlaps { if let id = item.programId { result[id] = .reserved } }
        for item in lists.skips { if let id = item.programId { result[id] = .skipped } }
        for item in lists.conflicts { if let id = item.programId { result[id] = .conflict } }
        return result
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
