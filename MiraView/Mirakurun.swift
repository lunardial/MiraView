import Foundation

// MARK: - Settings

enum AppSettings {
    static let mirakurunURLKey = "mirakurunURL"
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
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var client: MirakurunClient?

    struct Section: Identifiable {
        let id: String
        let title: String
        let services: [MirakurunService]
    }

    var sections: [Section] {
        let order = ["GR", "BS", "CS", "SKY"]
        let titles = ["GR": "地デジ", "BS": "BS", "CS": "CS", "SKY": "スカパー"]
        let grouped = Dictionary(grouping: services, by: { $0.channelType })
        let keys = grouped.keys.sorted {
            (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1)
        }
        return keys.map { Section(id: $0, title: titles[$0] ?? $0, services: grouped[$0] ?? []) }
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
        } catch {
            services = []
            errorMessage = error.localizedDescription
            return
        }
        await refreshNowPlaying()
    }

    func refreshNowPlaying() async {
        guard let client else { return }
        let targets = services
        await withTaskGroup(of: (Int64, String?).self) { group in
            for service in targets {
                group.addTask {
                    let program = try? await client.currentProgram(for: service)
                    return (service.id, program?.name)
                }
            }
            for await (id, name) in group {
                if let name { nowPlaying[id] = name }
            }
        }
    }

    private static func sortOrder(_ a: MirakurunService, _ b: MirakurunService) -> Bool {
        let typeOrder = ["GR": 0, "BS": 1, "CS": 2, "SKY": 3]
        let ta = typeOrder[a.channelType] ?? 9
        let tb = typeOrder[b.channelType] ?? 9
        if ta != tb { return ta < tb }
        let ka = a.remoteControlKeyId ?? 999
        let kb = b.remoteControlKeyId ?? 999
        if ka != kb { return ka < kb }
        return a.serviceId < b.serviceId
    }
}
