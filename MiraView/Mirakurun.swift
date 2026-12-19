import Foundation

// MARK: - Settings

enum AppSettings {
    static let mirakurunURLKey = "mirakurunURL"
    static let showSubchannelsKey = "showSubchannels"
    static let epgstationURLKey = "epgstationURL"
    static let guideDaysKey = "guideDays"
    static let guideChannelTypeKey = "guideChannelType"
    static let seekIntervalKey = "seekInterval"
    static let deinterlaceKey = "deinterlaceMode"
}

/// VLC のインターレース解除の方式
enum DeinterlaceMode: String, CaseIterable, Identifiable {
    case yadif2x, yadif, x, bob, linear, blend, off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .yadif2x: return "Yadif 2x（なめらか・標準）"
        case .yadif: return "Yadif（30コマ・軽め）"
        case .x: return "X（文字のちらつきに強め）"
        case .bob: return "Bob（軽い・ちらつきやすい）"
        case .linear: return "Linear（軽い）"
        case .blend: return "Blend（ちらつかない・残像あり）"
        case .off: return "オフ"
        }
    }

    static var current: DeinterlaceMode {
        DeinterlaceMode(rawValue: UserDefaults.standard.string(forKey: AppSettings.deinterlaceKey) ?? "") ?? .yadif2x
    }

    /// VLCMediaPlayer に渡すオプション
    var vlcOptions: [String] {
        self == .off ? ["--deinterlace=0"] : ["--deinterlace=1", "--deinterlace-mode=\(rawValue)"]
    }
}

/// サブチャンネルの判定
/// - 地デジ: 同じ放送局（networkId）のうち serviceId が最小のもの
/// - BS: serviceId の十の位まで同じもの（例: 151/152/153）のうち最小のもの
/// - それ以外: すべてメイン扱い
enum Subchannel {
    static func mainIds<T>(_ items: [T],
                           type: (T) -> String,
                           networkId: (T) -> Int,
                           serviceId: (T) -> Int,
                           id: (T) -> Int64) -> Set<Int64> {
        var best: [String: (serviceId: Int, id: Int64)] = [:]
        for item in items {
            let key: String
            switch type(item) {
            case "GR": key = "GR-\(networkId(item))"
            case "BS": key = "BS-\(serviceId(item) / 10)"
            default: key = "\(type(item))-\(id(item))"
            }
            if let current = best[key], current.serviceId <= serviceId(item) { continue }
            best[key] = (serviceId(item), id(item))
        }
        return Set(best.values.map { $0.id })
    }

    /// 地デジ → BS → CS → その他、リモコン番号、serviceId の順
    static func order(type: String, remoteKey: Int?, serviceId: Int) -> (Int, Int, Int) {
        let typeOrder = ["GR": 0, "BS": 1, "CS": 2, "SKY": 3]
        return (typeOrder[type] ?? 9, remoteKey ?? 999, serviceId)
    }
}

extension String {
    /// "192.168.1.10:40772" のような入力も受け付けて、末尾の / を除いたURLにする
    var normalizedBaseURL: URL? {
        var s = trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)
    }
}

// MARK: - Models (Mirakurun API)

struct MirakurunChannel: Decodable, Hashable {
    let type: String      // "GR" / "BS" / "CS" / "SKY"
    let channel: String
}

struct MirakurunService: Decodable, Identifiable, Hashable {
    let id: Int64
    let serviceId: Int
    let networkId: Int
    let name: String
    let type: Int
    let remoteControlKeyId: Int?
    let channel: MirakurunChannel?
    let hasLogoData: Bool?    // 放送波から局ロゴを取得済みか

    var channelType: String { channel?.type ?? "OTHER" }
}

struct MirakurunProgram: Decodable {
    let id: Int64
    let serviceId: Int
    let networkId: Int
    let startAt: Int64    // ミリ秒
    let duration: Int64   // ミリ秒
    let name: String?

    var startDate: Date { Date(timeIntervalSince1970: Double(startAt) / 1000) }
    var endDate: Date { Date(timeIntervalSince1970: Double(startAt + duration) / 1000) }
}

enum MirakurunError: LocalizedError {
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "Mirakurunがエラーを返しました（HTTP \(code)）"
        }
    }
}

// MARK: - Client

struct MirakurunClient {
    let baseURL: URL

    func services() async throws -> [MirakurunService] {
        let data = try await get(baseURL.appendingPathComponent("api/services"))
        return try JSONDecoder().decode([MirakurunService].self, from: data)
    }

    func currentProgram(for service: MirakurunService) async throws -> MirakurunProgram? {
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/programs"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "networkId", value: String(service.networkId)),
            URLQueryItem(name: "serviceId", value: String(service.serviceId)),
        ]
        let data = try await get(comps.url!)
        let programs = try JSONDecoder().decode([MirakurunProgram].self, from: data)
        let now = Date()
        return programs.first { $0.startDate <= now && now < $0.endDate }
    }

    /// 局ロゴ（放送波に含まれるPNG）
    func logoURL(for service: MirakurunService) -> URL {
        baseURL.appendingPathComponent("api/services/\(service.id)/logo")
    }

    /// 無変換TS（decode=1 でMirakurun側のスクランブル解除を使う）
    func streamURL(for service: MirakurunService) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/services/\(service.id)/stream"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "decode", value: "1")]
        return comps.url!
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MirakurunError.http(http.statusCode)
        }
        return data
    }
}

// MARK: - Store

@MainActor
final class ChannelStore: ObservableObject {
    @Published var services: [MirakurunService] = []
    @Published var nowPlaying: [Int64: String] = [:]
    /// 放送中の番組（時刻つき。ホームの進み具合バーに使う）
    @Published var nowPrograms: [Int64: MirakurunProgram] = [:]
    private var lastNowPlayingRefresh = Date.distantPast
    private var lastProgramAttempt: [Int64: Date] = [:]
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var client: MirakurunClient?
    @Published var showSubchannels = UserDefaults.standard.bool(forKey: AppSettings.showSubchannelsKey)

    /// 一覧とチャンネル切り替えの対象。サブチャンネルを隠す設定ならメインだけにする
    var visibleServices: [MirakurunService] {
        showSubchannels ? services : Self.mainServices(of: services)
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let services: [MirakurunService]
    }

    var sections: [Section] {
        let order = ["GR", "BS", "CS", "SKY"]
        let titles = ["GR": "地デジ", "BS": "BS", "CS": "CS", "SKY": "スカパー"]
        let grouped = Dictionary(grouping: visibleServices, by: { $0.channelType })
        let keys = grouped.keys.sorted {
            (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1)
        }
        return keys.map { Section(id: $0, title: titles[$0] ?? $0, services: grouped[$0] ?? []) }
    }

    func logoURL(for service: MirakurunService) -> URL? {
        guard service.hasLogoData == true, let client else { return nil }
        return client.logoURL(for: service)
    }

    func load(baseURL: URL) async {
        let client = MirakurunClient(baseURL: baseURL)
        self.client = client
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let all = try await client.services()
            // type 1 = デジタルTVサービス（ラジオやデータ放送を除く）
            services = all.filter { $0.type == 1 }.sorted(by: Self.sortOrder)
            nowPlaying = [:]
            nowPrograms = [:]
        } catch {
            services = []
            errorMessage = error.localizedDescription
            return
        }
        await refreshNowPlaying()
    }

    func refreshNowPlaying() async {
        guard let client else { return }
        lastNowPlayingRefresh = Date()
        let targets = services
        await withTaskGroup(of: (Int64, MirakurunProgram?).self) { group in
            for service in targets {
                group.addTask {
                    let program = try? await client.currentProgram(for: service)
                    return (service.id, program)
                }
            }
            for await (id, program) in group {
                if let program {
                    nowPrograms[id] = program
                    if let name = program.name { nowPlaying[id] = name }
                }
            }
        }
    }

    /// 放送が終わった局だけ、次の番組を取り直す（画面を開いている間、数秒ごとに呼ぶ）。
    /// 次の番組の情報がまだ来ていないこともあるので、同じ局は15秒（番組情報がない局は60秒）あけて再確認する
    func refreshEndedPrograms() async {
        guard let client else { return }
        let now = Date()
        let targets = visibleServices.filter { service in
            let program = nowPrograms[service.id]
            let ended = program.map { $0.endDate <= now } ?? true
            guard ended else { return false }
            let wait: TimeInterval = program == nil ? 60 : 15
            if let last = lastProgramAttempt[service.id], now.timeIntervalSince(last) < wait { return false }
            return true
        }
        guard !targets.isEmpty else { return }
        for service in targets { lastProgramAttempt[service.id] = now }
        await withTaskGroup(of: (Int64, MirakurunProgram?).self) { group in
            for service in targets {
                group.addTask {
                    let program = try? await client.currentProgram(for: service)
                    return (service.id, program)
                }
            }
            for await (id, program) in group {
                if let program {
                    nowPrograms[id] = program
                    if let name = program.name { nowPlaying[id] = name }
                }
            }
        }
    }

    /// 放送中の番組が変わっていそうなら取り直す（どれかの番組が終わっている、または1分以上たった）
    func refreshNowPlayingIfStale() async {
        let now = Date()
        let ended = nowPrograms.values.contains { $0.endDate <= now }
        if ended || now.timeIntervalSince(lastNowPlayingRefresh) > 60 {
            await refreshNowPlaying()
        }
    }

    static func mainServices(of services: [MirakurunService]) -> [MirakurunService] {
        let keep = Subchannel.mainIds(services, type: { $0.channelType }, networkId: { $0.networkId },
                                      serviceId: { $0.serviceId }, id: { $0.id })
        return services.filter { keep.contains($0.id) }
    }

    private static func sortOrder(_ a: MirakurunService, _ b: MirakurunService) -> Bool {
        Subchannel.order(type: a.channelType, remoteKey: a.remoteControlKeyId, serviceId: a.serviceId)
            < Subchannel.order(type: b.channelType, remoteKey: b.remoteControlKeyId, serviceId: b.serviceId)
    }
}
