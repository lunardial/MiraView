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

enum ReserveState {
    case reserved, conflict, skipped
}

struct EPGReserveItem: Decodable, Identifiable {
    let id: Int
    let ruleId: Int?
    let isSkip: Bool
    let isConflict: Bool
    let isOverlap: Bool
    let isTimeSpecified: Bool?
    let programId: Int64?
    let channelId: Int64
    let channelType: String?   // 古いEPGStationでは返ってこない
    let startAt: Int64
    let endAt: Int64
    let name: String
    let description: String?
    let extended: String?
    let genre1: Int?

    private enum CodingKeys: String, CodingKey {
        case id, ruleId, isSkip, isConflict, isOverlap, isTimeSpecified, programId, channelId
        case channelType, startAt, endAt, name, description, extended, genre1
    }

    // EPGStation のDBがMySQL/PostgreSQLだと、bigint の列（channelId など）が文字列で返ってくるため、
    // 数値・文字列のどちらでも読めるようにする
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try Int(c.flexibleInt64(.id))
        ruleId = try c.flexibleInt64IfPresent(.ruleId).map { Int($0) }
        isSkip = try c.flexibleBool(.isSkip)
        isConflict = try c.flexibleBool(.isConflict)
        isOverlap = try c.flexibleBool(.isOverlap)
        isTimeSpecified = try c.flexibleBoolIfPresent(.isTimeSpecified)
        programId = try c.flexibleInt64IfPresent(.programId)
        channelId = try c.flexibleInt64(.channelId)
        channelType = try c.decodeIfPresent(String.self, forKey: .channelType)
        startAt = try c.flexibleInt64(.startAt)
        endAt = try c.flexibleInt64(.endAt)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        extended = try c.decodeIfPresent(String.self, forKey: .extended)
        genre1 = try c.flexibleInt64IfPresent(.genre1).map { Int($0) }
    }

    var startDate: Date { Date(timeIntervalSince1970: Double(startAt) / 1000) }
    var endDate: Date { Date(timeIntervalSince1970: Double(endAt) / 1000) }

    var state: ReserveState {
        if isConflict { return .conflict }
        if isSkip { return .skipped }
        return .reserved
    }

    /// 番組表・詳細画面と同じ形にする（時刻指定予約で番組IDがない場合は、予約IDから負の値を作る）
    var programKey: Int64 { programId ?? -Int64(id) }

    var asProgram: EPGProgram {
        EPGProgram(id: programKey, channelId: channelId, startAt: startAt, endAt: endAt,
                   name: name, description: description, extended: extended, genre1: genre1)
    }
}

struct EPGVideoFile: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let filename: String?
    let type: String       // "ts" / "encoded"
    let size: Int64

    private enum CodingKeys: String, CodingKey { case id, name, filename, type, size }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try Int(c.flexibleInt64(.id))
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        filename = try c.decodeIfPresent(String.self, forKey: .filename)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "ts"
        size = try c.flexibleInt64IfPresent(.size) ?? 0
    }

    var isTS: Bool { type == "ts" }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

struct EPGRecordedItem: Decodable, Identifiable, Hashable {
    let id: Int
    let ruleId: Int?
    let programId: Int64?
    let channelId: Int64
    let startAt: Int64
    let endAt: Int64
    let name: String
    let description: String?
    let extended: String?
    let isRecording: Bool
    let isEncoding: Bool
    let isProtected: Bool
    let thumbnails: [Int]
    let videoFiles: [EPGVideoFile]

    private enum CodingKeys: String, CodingKey {
        case id, ruleId, programId, channelId, startAt, endAt, name, description, extended
        case isRecording, isEncoding, isProtected, thumbnails, videoFiles
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try Int(c.flexibleInt64(.id))
        ruleId = try c.flexibleInt64IfPresent(.ruleId).map { Int($0) }
        programId = try c.flexibleInt64IfPresent(.programId)
        channelId = try c.flexibleInt64(.channelId)
        startAt = try c.flexibleInt64(.startAt)
        endAt = try c.flexibleInt64(.endAt)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        extended = try c.decodeIfPresent(String.self, forKey: .extended)
        isRecording = try c.flexibleBool(.isRecording)
        isEncoding = try c.flexibleBool(.isEncoding)
        isProtected = try c.flexibleBool(.isProtected)
        thumbnails = (try? c.decodeIfPresent([Int].self, forKey: .thumbnails)) ?? []
        videoFiles = try c.decodeIfPresent([EPGVideoFile].self, forKey: .videoFiles) ?? []
    }

    var startDate: Date { Date(timeIntervalSince1970: Double(startAt) / 1000) }
    var endDate: Date { Date(timeIntervalSince1970: Double(endAt) / 1000) }
    var duration: TimeInterval { Double(endAt - startAt) / 1000 }

    /// 並び：元のTS → エンコード済み の順
    var playableFiles: [EPGVideoFile] {
        videoFiles.sorted { ($0.isTS ? 0 : 1, $0.id) < ($1.isTS ? 0 : 1, $1.id) }
    }

    /// 一覧をタップしたときに再生するファイル（元のTSがあればそれ）
    var defaultFile: EPGVideoFile? { playableFiles.first }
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

    /// 予約の一覧（録画予約タブと、番組表の予約マークの元データ）
    func reserves() async throws -> [EPGReserveItem] {
        struct Reserves: Decodable { let reserves: [EPGReserveItem] }
        let data = try await send(path: "api/reserves", query: [
            "type": "all",
            "isHalfWidth": "true",
            "offset": "0",
            "limit": "1000",
        ])
        return try JSONDecoder().decode(Reserves.self, from: data).reserves
    }

    /// 録画番組の一覧（新しい順）
    func recorded(offset: Int, limit: Int, keyword: String?) async throws -> (items: [EPGRecordedItem], total: Int) {
        struct Records: Decodable { let records: [EPGRecordedItem]; let total: Int }
        var query = [
            "isHalfWidth": "true",
            "offset": String(offset),
            "limit": String(limit),
        ]
        if let keyword, !keyword.isEmpty { query["keyword"] = keyword }
        let data = try await send(path: "api/recorded", query: query)
        let records = try JSONDecoder().decode(Records.self, from: data)
        return (records.records, records.total)
    }

    func thumbnailURL(_ thumbnailId: Int) -> URL {
        baseURL.appendingPathComponent("api/thumbnails/\(thumbnailId)")
    }

    func videoURL(_ videoFileId: Int) -> URL {
        baseURL.appendingPathComponent("api/videos/\(videoFileId)")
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

extension KeyedDecodingContainer {
    func flexibleInt64IfPresent(_ key: Key) throws -> Int64? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key) { return Int64(value) }
        let text = try decode(String.self, forKey: key)
        guard let value = Int64(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self,
                                                   debugDescription: "数値として読めません: \(text)")
        }
        return value
    }

    func flexibleInt64(_ key: Key) throws -> Int64 {
        guard let value = try flexibleInt64IfPresent(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "値がありません"))
        }
        return value
    }

    func flexibleBoolIfPresent(_ key: Key) throws -> Bool? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        let text = try decode(String.self, forKey: key).lowercased()
        return text == "true" || text == "1"
    }

    func flexibleBool(_ key: Key) throws -> Bool {
        try flexibleBoolIfPresent(key) ?? false
    }
}

extension Error {
    /// 読み取り失敗のときは、どの項目で失敗したかが分かるメッセージにする
    var readableDescription: String {
        guard let error = self as? DecodingError else { return localizedDescription }
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case .typeMismatch(let type, let context):
            return "データの読み取りに失敗しました（\(path(context)) が \(type) ではありません）"
        case .valueNotFound(_, let context):
            return "データの読み取りに失敗しました（\(path(context)) が空です）"
        case .keyNotFound(let key, let context):
            return "データの読み取りに失敗しました（\(path(context)).\(key.stringValue) がありません）"
        case .dataCorrupted(let context):
            return "データの読み取りに失敗しました（\(path(context))：\(context.debugDescription)）"
        @unknown default:
            return localizedDescription
        }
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
            errorMessage = error.readableDescription
            isLoading = false
            return
        }
        isLoading = false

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
