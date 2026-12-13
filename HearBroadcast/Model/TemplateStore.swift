// 模板庫、站點資料、防偽信任資料（trust.json）：App 內建一份（離線可用），有網路時到 GitHub Pages 檢查新版。

import Foundation
import HearKit
import Observation

@MainActor
@Observable
final class TemplateStore {
    enum Source: String { case bundled, downloaded }
    enum UpdateResult: Equatable {
        case updated(Int)
        case upToDate
        case failed(String)
    }

    /// 網頁版部署的資料（與站務端同一份）
    static let remoteBase = URL(string: "https://wei0731-95.github.io/hear-broadcast/data/")!

    private(set) var pack: TemplatePack
    private(set) var stations: StationsFile
    /// 防偽信任資料（各車站公鑰與時間槽錨點）
    private(set) var trust: TrustStore
    private(set) var trustSource: Source = .bundled
    private(set) var source: Source = .bundled
    private(set) var lastChecked: Date?
    private(set) var isChecking = false
    private(set) var lastResult: UpdateResult?

    private static var cacheDir: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "data", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        // 內建資料一定要能讀；讀不到代表 App 打包錯誤
        let bundledPack = try! TemplatePack.decode(Data(contentsOf: Bundle.main.url(forResource: "template-pack", withExtension: "json")!))
        let bundledStations = try! StationsFile.decode(Data(contentsOf: Bundle.main.url(forResource: "stations", withExtension: "json")!))
        pack = bundledPack
        stations = bundledStations
        let bundledTrust = try! TrustStore.decode(Data(contentsOf: Bundle.main.url(forResource: "trust", withExtension: "json")!))
        trust = bundledTrust
        // 下載過、而且涵蓋得比內建久：使用下載的版本
        if let t = try? TrustStore.decode(Data(contentsOf: Self.cacheDir.appending(path: "trust.json"))),
           (t.expiresDay ?? 0) >= (bundledTrust.expiresDay ?? 0) {
            trust = t
            trustSource = .downloaded
        }
        lastChecked = UserDefaults.standard.object(forKey: "data.lastChecked") as? Date
        // 之前下載過、而且不比內建舊：使用下載的版本
        if let p = try? TemplatePack.decode(Data(contentsOf: Self.cacheDir.appending(path: "template-pack.json"))),
           let s = try? StationsFile.decode(Data(contentsOf: Self.cacheDir.appending(path: "stations.json"))),
           p.packVersion == bundledPack.packVersion || isNewerPack(p.packVersion, bundledPack.packVersion) {
            pack = p
            stations = s
            source = .downloaded
        }
    }

    func station(_ id: Int?) -> Station? { stations.station(id) }

    /// 防偽資料已過期（錨點用完）：所有廣播都會變成無法驗證
    var trustExpired: Bool { (trust.expiresAt ?? .distantPast) < .now }

    /// 信任資料裡有車站使用展示用的公開金鑰（任何人都能產生「通過驗證」的廣播）
    var usesDemoKeys: Bool { trust.stations.values.contains { $0.publicKey == DemoKeys.secrets.publicKey } }

    /// 檢查線上是否有新版模板庫或站點資料；有就下載並套用
    @discardableResult
    func checkForUpdate() async -> UpdateResult {
        if isChecking { return lastResult ?? .upToDate }
        isChecking = true
        defer { isChecking = false }
        let result: UpdateResult
        do {
            async let packData = Self.fetch("template-pack.json")
            async let stationsData = Self.fetch("stations.json")
            let (pd, sd) = try await (packData, stationsData)
            let p = try TemplatePack.decode(pd)
            let s = try StationsFile.decode(sd)
            let newerPack = isNewerPack(p.packVersion, pack.packVersion)
            let samePack = p.packVersion == pack.packVersion
            if newerPack || (samePack && (p != pack || s != stations)) {
                try pd.write(to: Self.cacheDir.appending(path: "template-pack.json"), options: .atomic)
                try sd.write(to: Self.cacheDir.appending(path: "stations.json"), options: .atomic)
                pack = p
                stations = s
                source = .downloaded
                result = .updated(p.packVersion)
            } else {
                result = .upToDate
            }
            await updateTrust()
            lastChecked = .now
            UserDefaults.standard.set(lastChecked, forKey: "data.lastChecked")
        } catch {
            result = .failed(error.localizedDescription)
        }
        lastResult = result
        return result
    }

    /// 線上的 trust.json 格式正確、而且和目前的不同（延長期限或換金鑰）：套用。失敗時保留目前的資料。
    private func updateTrust() async {
        guard let data = try? await Self.fetch("trust.json"), let t = try? TrustStore.decode(data), t != trust
        else { return }
        try? data.write(to: Self.cacheDir.appending(path: "trust.json"), options: .atomic)
        trust = t
        trustSource = .downloaded
    }

    private static func fetch(_ name: String) async throws -> Data {
        var req = URLRequest(url: remoteBase.appending(path: name), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
