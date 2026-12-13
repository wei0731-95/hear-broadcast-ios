// 與網頁版 tests/ 相同的情境、種子與門檻（README 第 5 節）。
// 請用 `swift test -c release` 執行（Debug 版的浮點迴圈很慢）。

import HearKit
import XCTest

final class ReedSolomonTests: XCTestCase {
    func testRandomMessagesUpToThreeErrors() throws {
        let rng = Rng(1)
        for _ in 0..<2000 {
            let len = 1 + Int(rng.next() * 40)
            let msg = (0..<len).map { _ in Int(rng.next() * 256) }
            var cw = rsEncode(msg, nsym: 6)
            let errs = Int(rng.next() * 4)
            var used = Set<Int>()
            while used.count < errs {
                let p = Int(rng.next() * Double(cw.count))
                if used.insert(p).inserted { cw[p] ^= 1 + Int(rng.next() * 255) }
            }
            let r = try rsDecode(cw, nsym: 6)
            XCTAssertEqual(r.data, msg)
        }
    }

    func testFourToSevenErrorsNeverMiscorrectWithReserve() {
        let rng = Rng(2)
        var wrong = 0
        for _ in 0..<1000 {
            let msg = (0..<8).map { _ in Int(rng.next() * 256) }
            var cw = rsEncode(msg, nsym: 6)
            let errs = 4 + Int(rng.next() * 4)
            var used = Set<Int>()
            while used.count < errs {
                let p = Int(rng.next() * Double(cw.count))
                if used.insert(p).inserted { cw[p] ^= 1 + Int(rng.next() * 255) }
            }
            if let r = try? rsDecode(cw, nsym: 6, reserve: 2), r.data != msg { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0)
    }

    func testErasures() throws {
        let rng = Rng(3)
        for _ in 0..<1000 {
            let msg = (0..<8).map { _ in Int(rng.next() * 256) }
            var cw = rsEncode(msg, nsym: 6)
            var pos = Set<Int>()
            while pos.count < 6 { pos.insert(Int(rng.next() * Double(cw.count))) }
            for p in pos { cw[p] = Int(rng.next() * 256) }
            let r = try rsDecode(cw, nsym: 6, erasures: Array(pos))
            XCTAssertEqual(r.data, msg)
        }
    }
}

final class ProtocolTests: XCTestCase {
    private let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]

    func testRoundTrip() throws {
        let t = BroadcastMessage(stationId: 1, platform: 2, seq: 255, body: .template(packVersion: 3, templateId: 4, p1: 5, p2: 6), token: token)
        let bytes = try encodeMessage(t)
        XCTAssertEqual(bytes.count, TEMPLATE_BYTES)
        XCTAssertEqual(bytes[0], 0x31)
        XCTAssertEqual(Array(bytes.suffix(8)), token)
        XCTAssertEqual(try decodeMessage(bytes), t)
        let x = BroadcastMessage(stationId: 0, platform: 0, seq: 0, body: .text("月台變更 Platform 2"), token: token)
        XCTAssertEqual(try decodeMessage(encodeMessage(x)), x)
        // 文字剛好 36 bytes（12 個中文字）可以，多一個字就不行
        let max = BroadcastMessage(stationId: 0, platform: 0, seq: 0, body: .text(String(repeating: "字", count: 12)))
        XCTAssertEqual(try encodeMessage(max).count, DEFAULTS.maxLen)
        XCTAssertThrowsError(try encodeMessage(.init(stationId: 1, platform: 1, seq: 1, body: .text(String(repeating: "字", count: 13)))))
    }

    func testSignaturePart() throws {
        let part = SignaturePart(stationId: 7, seq: 13, part: 1, data: (0..<32).map(UInt8.init))
        let bytes = try encodeSignaturePart(part)
        XCTAssertEqual(bytes.count, 36)
        XCTAssertEqual(try decodePacket(bytes), .signature(part))
        XCTAssertThrowsError(try decodeMessage(bytes), "簽章片段不是廣播訊息")
        var bad = bytes
        bad[3] = 2
        XCTAssertThrowsError(try decodePacket(bad), "片段編號超出範圍")
        XCTAssertThrowsError(try decodePacket(Array(bytes.dropLast())), "長度不符")
    }

    func testRejectsInvalid() throws {
        let z = [UInt8](repeating: 0, count: 8)
        XCTAssertThrowsError(try decodePacket([0x11, 1, 1, 1, 1, 1, 1, 1] + z))  // 版本 1
        XCTAssertThrowsError(try decodePacket([0x31, 1, 16, 1, 1, 1, 1, 1] + z))  // 月台 16
        XCTAssertThrowsError(try decodePacket([0x31, 1, 1, 1, 1, 1, 1] + z))  // 模板長度 15
        XCTAssertThrowsError(try decodePacket([0x32, 1, 1, 1, 0xff, 0xfe] + z))  // 非法 UTF-8
        XCTAssertThrowsError(try decodePacket([0x32, 1, 1, 1] + z))  // 文字是空的
        XCTAssertThrowsError(try encodeMessage(.init(stationId: 1, platform: 1, seq: 1, body: .template(packVersion: 1, templateId: 1, p1: 0, p2: 0), token: [1, 2])))
    }

    func testRejectsProtocolV2() {
        // 舊版 v2 的模板封包（8 bytes、版本 2）：v3 互不相容，一律拒收
        XCTAssertThrowsError(try decodePacket([0x21, 1, 1, 1, 1, 3, 0, 0]))
        XCTAssertThrowsError(try decodePacket([0x21, 1, 1, 1, 1, 3, 0, 0] + [UInt8](repeating: 0, count: 8)))
    }

    func testNewerPack() {
        XCTAssertTrue(isNewerPack(2, 1))
        XCTAssertTrue(isNewerPack(0, 255))
        XCTAssertFalse(isNewerPack(1, 1))
        XCTAssertFalse(isNewerPack(1, 2))
    }
}

final class ChannelTests: XCTestCase {
    /// 測試 3：通道模擬，每種情境 30 次，48 kHz → 44.1／48 kHz
    private func check(_ standard: Bool, _ cases: [(String, ChannelOptions, Double)]) {
        let cfg = makeConfig(19500, standard: standard)
        for (name, ch, minRate) in cases {
            for fsRx in [44100.0, 48000] {
                let s = runTrials(30) { i in TrialSpec(cfg: cfg, ch: ch, opts: .default, rng: Rng(10_000 + i), fsRx: fsRx) }
                print("\(standard ? "標準" : "穩定") \(name) → \(Int(fsRx)) Hz：\(s.ok)/30（錯誤 \(s.wrong)）")
                XCTAssertGreaterThanOrEqual(s.rate, minRate, "\(name) @ \(fsRx)")
                XCTAssertEqual(s.wrong, 0)
            }
            let b = runTrials(30) { i in TrialSpec(cfg: cfg, ch: ch, opts: .baseline, rng: Rng(10_000 + i)) }
            print("baseline \(name)：\(b.ok)/30")
            XCTAssertGreaterThanOrEqual(b.rate, minRate, "baseline \(name)")
        }
    }

    func testStandardMode() {
        check(true, [
            ("安靜", Scenario.quiet, 1.0),
            ("中等", Scenario.medium, 0.95),
            ("強", Scenario.strong, 0.8),
            ("高頻衰減＋安靜", Scenario.hfQuiet, 0.95),
            ("高頻衰減＋中等", Scenario.hfMedium, 0.7),
        ])
    }

    func testStableMode() {
        check(false, [
            ("安靜", Scenario.quiet, 1.0),
            ("中等", Scenario.medium, 0.95),
            ("強", Scenario.strong, 0.8),
            ("高頻衰減＋安靜", Scenario.hfQuiet, 0.95),
            ("高頻衰減＋中等", Scenario.hfMedium, 0.75),
        ])
    }
}

final class AutoReceiverTests: XCTestCase {
    /// 測試 4：8 組設定輪流發送，解碼與鎖定
    func testAutoDetect() {
        for (label, opts) in [("預設", RxOptions.default), ("baseline", RxOptions.baseline)] {
            for (name, ch, minRate) in [("安靜", Scenario.quiet, 0.95), ("中等", Scenario.medium, 0.95), ("強", Scenario.strong, 0.8)] {
                let s = runTrials(32) { i in TrialSpec(cfg: candidateAt(i), ch: ch, opts: opts, rng: Rng(20_000 + i), auto: true) }
                print("自動偵測（\(label)）\(name)：解碼 \(s.ok)/32、鎖定 \(s.lock)/32")
                XCTAssertGreaterThanOrEqual(s.rate, minRate)
                XCTAssertGreaterThanOrEqual(s.lockRate, minRate)
                XCTAssertEqual(s.wrong, 0)
            }
        }
    }

    func testNoFalseAlarmsInSixtySecondsOfNoise() {
        for opts in [RxOptions.default, .baseline] {
            let rng = Rng(99)
            let fs = 44100.0
            var msgs = 0
            let a = AutoReceiver(fs: fs, opts: opts, onEvent: { if $0.isOK { msgs += 1 } })
            for _ in 0..<60 {
                let x = (0..<Int(fs)).map { _ in Float((rng.next() * 2 - 1) * 0.1) }
                var i = 0
                while i < x.count {
                    a.push(Array(x[i..<min(x.count, i + 4096)]))
                    i += 4096
                }
            }
            XCTAssertEqual(msgs, 0)
        }
    }

    func testRelocksAfterConfigChange() {
        let fs = 44100.0
        var got: [UInt8] = []
        var locks: [ModemConfig?] = []
        let a = AutoReceiver(
            fs: fs, opts: .default, relockSec: 3,
            onEvent: { if case .message(let m) = $0 { got.append(m.payload[0]) } },
            onLock: { locks.append($0) })
        func feed(_ x: [Float]) {
            var i = 0
            while i < x.count {
                a.push(Array(x[i..<min(x.count, i + 4096)]))
                i += 4096
            }
        }
        let silence = [Float](repeating: 0, count: Int(fs))
        let p1 = try! encodeMessage(.init(stationId: 1, platform: 1, seq: 1, body: .template(packVersion: 1, templateId: 1, p1: 0, p2: 0)))
        var p2 = p1
        p2[3] = 2
        let c1 = CANDIDATES[0]
        let c2 = CANDIDATES[5]
        feed(silence)
        feed(resampleDoppler(synthesize(p1.map(Int.init), c1, fs: 48000, amp: 0.3), fsTx: 48000, fsRx: fs, velocity: .constant(0)).map { $0 * 0.1 })
        feed(silence)
        XCTAssertEqual(a.locked, c1)
        for _ in 0..<4 { feed(silence) }
        XCTAssertNil(a.locked, "沒收到訊號 3 秒後應回到掃描")
        feed(resampleDoppler(synthesize(p2.map(Int.init), c2, fs: 48000, amp: 0.3), fsTx: 48000, fsRx: fs, velocity: .constant(0)).map { $0 * 0.1 })
        feed(silence)
        XCTAssertEqual(a.locked, c2)
        XCTAssertEqual(got.count, 2)
    }
}

final class DopplerTests: XCTestCase {
    private let velocities: [String] = ["0", "0.5", "-0.5", "1", "-1", "1.5", "-1.5", "walk"]

    private func velocity(_ v: String, _ rng: Rng) -> Velocity {
        v == "walk" ? walkingVelocity(rng) : .constant(Double(v)!)
    }

    /// 測試 5-1：手動指定設定（標準、穩定），安靜 ≥ 95%、中等 ≥ 85%
    func testManual() {
        for standard in [true, false] {
            let cfg = makeConfig(19500, standard: standard)
            for (label, ch, minRate) in [("安靜", Scenario.quiet, 0.95), ("中等", Scenario.medium, 0.85)] {
                for v in velocities {
                    let s = runTrials(30) { i in
                        let rng = Rng(30_000 + i)
                        var c = ch
                        c.velocity = self.velocity(v, rng)
                        return TrialSpec(cfg: cfg, ch: c, opts: .default, rng: rng)
                    }
                    print("都卜勒 \(standard ? "標準" : "穩定") \(label) \(v) m/s：\(s.ok)/30")
                    XCTAssertGreaterThanOrEqual(s.rate, minRate, "\(label) \(v)")
                    XCTAssertEqual(s.wrong, 0)
                }
            }
        }
    }

    /// 測試 5-1：自動偵測模式
    func testAuto() {
        for (label, ch, minRate) in [("安靜", Scenario.quiet, 0.95), ("中等", Scenario.medium, 0.85)] {
            for v in velocities {
                let s = runTrials(32) { i in
                    let rng = Rng(40_000 + i)
                    var c = ch
                    c.velocity = self.velocity(v, rng)
                    return TrialSpec(cfg: candidateAt(i), ch: c, opts: .default, rng: rng, auto: true)
                }
                print("都卜勒 自動 \(label) \(v) m/s：解碼 \(s.ok)/32、鎖定 \(s.lock)/32")
                XCTAssertGreaterThanOrEqual(s.rate, minRate, "\(label) \(v)")
                XCTAssertGreaterThanOrEqual(s.lockRate, minRate)
                XCTAssertEqual(s.wrong, 0)
            }
        }
    }
}

final class NoiseTests: XCTestCase {
    /// 測試 5-2：重送合併（極強噪音）
    func testCombiningExtreme() {
        let n = 40
        var noComb = RxOptions.default
        noComb.combining = false
        let single = runTrials(n) { i in TrialSpec(ch: Scenario.extreme, opts: noComb, rng: Rng(50_000 + i)) }
        let twice = runTrials(n) { i in TrialSpec(ch: Scenario.extreme, opts: noComb, rng: Rng(50_000 + i), repeats: 2) }
        let comb = runTrials(n) { i in TrialSpec(ch: Scenario.extreme, opts: .default, rng: Rng(50_000 + i), repeats: 2) }
        print("極強噪音：單次 \(single.ok)/\(n)、兩次不合併 \(twice.ok)/\(n)、兩次＋合併 \(comb.ok)/\(n)")
        XCTAssertGreaterThanOrEqual(Double(comb.ok - single.ok) / Double(n), 0.1)
        XCTAssertGreaterThan(comb.ok, twice.ok)
        XCTAssertEqual(comb.wrong + twice.wrong + single.wrong, 0)
    }

    func testCombiningStrong() {
        let n = 40
        var noComb = RxOptions.default
        noComb.combining = false
        let single = runTrials(n) { i in TrialSpec(ch: Scenario.strong, opts: noComb, rng: Rng(80_000 + i)) }
        let comb = runTrials(n) { i in TrialSpec(ch: Scenario.strong, opts: .default, rng: Rng(80_000 + i), repeats: 2) }
        print("強噪音：單次 \(single.ok)/\(n)、兩次＋合併 \(comb.ok)/\(n)")
        XCTAssertGreaterThanOrEqual(comb.ok, single.ok)
        XCTAssertGreaterThanOrEqual(comb.rate, 0.95)
        XCTAssertEqual(comb.wrong, 0)
    }

    func testErasureNotWorseThanBaseline() {
        let n = 40
        var era = RxOptions.baseline
        era.erasure = true
        let base = runTrials(n) { i in TrialSpec(ch: Scenario.strong, opts: .baseline, rng: Rng(51_000 + i)) }
        let e = runTrials(n) { i in TrialSpec(ch: Scenario.strong, opts: era, rng: Rng(51_000 + i)) }
        print("baseline \(base.ok)/\(n)、軟判決＋抹除 \(e.ok)/\(n)")
        XCTAssertGreaterThanOrEqual(e.ok, base.ok)
        XCTAssertEqual(e.wrong, 0)
    }

    func testWhiteningNarrowbandInterference() {
        let n = 40
        var noW = RxOptions.default
        noW.whitening = false
        let mk: (RxOptions) -> (Int) -> TrialSpec = { opts in
            { i in
                let rng = Rng(52_000 + i)
                var ch = Scenario.medium
                ch.tones = [(19500 + 50 * Double(2 + Int(rng.next() * 16)), 0.004)]
                return TrialSpec(ch: ch, opts: opts, rng: rng)
            }
        }
        let a = runTrials(n, mk(noW))
        let b = runTrials(n, mk(.default))
        print("窄頻干擾：不白化 \(a.ok)/\(n)、白化 \(b.ok)/\(n)")
        XCTAssertGreaterThanOrEqual(b.ok, a.ok)
        XCTAssertEqual(a.wrong + b.wrong, 0)
    }

    /// 手持微動＋極強噪音（分段累積的情境），只檢查不出錯、記錄數字
    func testHandJitterExtremeNoWrong() {
        let s = runTrials(40) { i in
            let rng = Rng(60_000 + i)
            var ch = Scenario.extreme
            ch.velocity = handJitter(rng)
            ch.multipathMotion = true
            return TrialSpec(ch: ch, opts: .default, rng: rng)
        }
        print("極強＋手持微動：\(s.ok)/40")
        XCTAssertEqual(s.wrong, 0)
    }
}
