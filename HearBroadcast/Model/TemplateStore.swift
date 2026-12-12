// 模板庫與站點資料：App 內建一份（離線可用），有網路時到 GitHub Pages 檢查新版。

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
            lastChecked = .now
            UserDefaults.standard.set(lastChecked, forKey: "data.lastChecked")
        } catch {
            result = .failed(error.localizedDescription)
        }
        lastResult = result
        return result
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
