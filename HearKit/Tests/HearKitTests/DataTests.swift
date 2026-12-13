// 模板庫、字幕渲染、收件匣（去重／月台篩選）測試。

import HearKit
import XCTest

final class TemplateTests: XCTestCase {
    private func load() throws -> (TemplatePack, StationsFile) {
        let pack = try TemplatePack.decode(Data(contentsOf: Bundle.module.url(forResource: "Fixtures/template-pack", withExtension: "json")!))
        let st = try StationsFile.decode(Data(contentsOf: Bundle.module.url(forResource: "Fixtures/stations", withExtension: "json")!))
        return (pack, st)
    }

    func testBundledDataParsesAndRendersAllLanguages() throws {
        let (pack, st) = try load()
        XCTAssertFalse(pack.templates.isEmpty)
        let station = st.stations[0]
        let tr = PackTranslator(pack: pack, station: station)
        for t in pack.templates {
            for lang in Lang.allCases {
                let msg = BroadcastMessage(stationId: station.stationId, platform: 1, seq: 0,
                                           body: .template(packVersion: pack.packVersion, templateId: t.id, p1: 1, p2: 1))
                let text = try XCTUnwrap(tr.translate(msg, lang)).text
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(text.contains("{p1}") || text.contains("{p2}") || text.contains("{station}"), "\(t.id) \(lang)")
            }
        }
    }

    func testRenderPlaceholders() throws {
        let (pack, st) = try load()
        let t = try XCTUnwrap(pack.template(1))
        let dest = st.stations[0].destinations[0]
        let s = renderTemplate(t, p1: dest.id, p2: 15, station: st.stations[0], lang: .zh)
        XCTAssertTrue(s.contains(dest.name.zh))
        XCTAssertTrue(s.contains("15"))
        XCTAssertEqual(renderTemplate(t, p1: 250, p2: 3, station: nil, lang: .zh).contains("#250"), true)
        // 參數段落：目的地與分鐘數要被標成重點，接起來等於整句
        for lang in Lang.allCases {
            let parts = renderTemplateParts(t, p1: dest.id, p2: 15, station: st.stations[0], lang: lang)
            XCTAssertEqual(parts.map(\.text).joined(), renderTemplate(t, p1: dest.id, p2: 15, station: st.stations[0], lang: lang))
            XCTAssertEqual(Set(parts.filter(\.emphasized).map(\.text)), [dest.name[lang], "15"], "\(lang)")
        }
    }

    func testPreferredLanguage() {
        XCTAssertEqual(Lang.preferred(["ja-JP", "en"]), .ja)
        XCTAssertEqual(Lang.preferred(["fr-FR", "en-US"]), .en)
        XCTAssertEqual(Lang.preferred(["fr"]), .en)
        // 台語、客語不開放選擇
        XCTAssertEqual(Lang.preferred(["nan-TW", "en"]), .en)
    }
}

final class InboxTests: XCTestCase {
    private func msg(_ platform: Int, _ seq: Int, station: Int = 1, id: Int = 1) -> BroadcastMessage {
        .init(stationId: station, platform: platform, seq: seq, body: .template(packVersion: 1, templateId: id, p1: 0, p2: 0))
    }

    private let meta = { (q: Double) in ReceiveMeta(quality: q, fixed: 0, combined: false, emergency: false, verified: true) }

    func testDedupeWithin30Seconds() {
        let ib = Inbox()
        let t0 = Date()
        XCTAssertEqual(ib.receive(msg(1, 5), meta: meta(0.8), now: t0).status, .new)
        XCTAssertEqual(ib.receive(msg(1, 5), meta: meta(0.8), now: t0 + 10).status, .duplicate)
        XCTAssertEqual(ib.receive(msg(1, 5), meta: meta(0.8), now: t0 + 41).status, .new)
        // 兩台站務筆電 seq 撞號、內容不同
        XCTAssertEqual(ib.receive(msg(1, 5, id: 2), meta: meta(0.8), now: t0 + 42).status, .new)
    }

    func testPlatformFilterPicksHigherQuality() {
        let ib = Inbox()
        let t0 = Date()
        _ = ib.receive(msg(1, 1), meta: meta(0.9), now: t0)
        let a = ib.receive(msg(2, 2), meta: meta(0.4), now: t0 + 1).announcement
        XCTAssertEqual(ib.currentPlatform(t0 + 1), 1)
        XCTAssertEqual(a?.shown, false)
        let all = ib.receive(msg(0, 3), meta: meta(0.4), now: t0 + 2).announcement
        XCTAssertEqual(all?.shown, true)
        XCTAssertNil(ib.currentPlatform(t0 + 30))
    }

    func testOtherStationIgnored() {
        let ib = Inbox()
        _ = ib.receive(msg(1, 1, station: 1), meta: meta(0.9), now: Date())
        XCTAssertEqual(ib.receive(msg(1, 2, station: 7), meta: meta(0.9), now: Date()).status, .otherStation)
        XCTAssertEqual(ib.otherStation, 7)
    }

    func testAdvisor() {
        let m = stride(from: 18000.0, through: 21000, by: 250).map {
            BandMeasurement(freq: $0, levelDb: $0 <= 19750 ? -40 : -90, noiseDb: -80)
        }
        let a = adviseBand(m)
        XCTAssertEqual(a.f0, 19000)
    }
}
