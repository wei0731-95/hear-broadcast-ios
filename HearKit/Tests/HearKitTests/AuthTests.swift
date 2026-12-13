// 防偽（協定 v3）：時間槽令牌、信任資料、Ed25519 簽章、收件匣的防偽規則、站務端 → 乘客端完整流程。
// 對應網頁版 tests/auth.test.ts 與 tests/inbox.test.ts。

import CryptoKit
import HearKit
import XCTest

private let secrets = DemoKeys.secrets
private let NOW = ISO8601DateFormatter().date(from: "2027-03-15T08:00:10Z")!
private let DAY_SEC = 86_400.0

private func loadTrust() throws -> TrustStore {
    try TrustStore.decode(Data(contentsOf: Bundle.module.url(forResource: "Fixtures/trust", withExtension: "json")!))
}

/// 測試用：記憶體中產生前後一天的錨點（與 scripts/make-trust.ts 相同的算法），不讀檔
private func makeTrust(_ stationIds: [Int], firstDay: Int, days: Int) -> TrustStore {
    TrustStore(stations: stationIds.map { id in
        .init(stationId: id, publicKey: secrets.publicKey, firstDay: firstDay,
              anchors: (0..<days).flatMap { anchorFor(master: secrets.master, stationId: id, day: firstDay + $0) })
    })
}

final class TokenTests: XCTestCase {
    private let day = dayOfSlot(slotOf(NOW))
    private lazy var trust = makeTrust([1, 2], firstDay: day - 1, days: 3)
    private func v() -> TokenVerifier { TokenVerifier(trust: trust) }
    private func at(_ slots: Int) -> Date { NOW + Double(slots * SLOT_SEC) }

    func testCurrentTokenVerifies() {
        XCTAssertEqual(v().verify(stationId: 1, token: tokenFor(master: secrets.master, stationId: 1, at: NOW), now: NOW), .ok(slot: slotOf(NOW)))
    }

    func testToleranceNinetySeconds() {
        let token = tokenFor(master: secrets.master, stationId: 1, at: NOW)
        for d in [-TOLERANCE_SLOTS, TOLERANCE_SLOTS] { XCTAssertTrue(v().verify(stationId: 1, token: token, now: at(d)).ok, "\(d)") }
        for d in [-TOLERANCE_SLOTS - 1, TOLERANCE_SLOTS + 1, 20] { XCTAssertEqual(v().verify(stationId: 1, token: token, now: at(d)), .invalid, "\(d)") }
    }

    func testCachedTokenExpires() {
        let verifier = v()
        let token = tokenFor(master: secrets.master, stationId: 1, at: NOW)
        XCTAssertTrue(verifier.verify(stationId: 1, token: token, now: NOW).ok)
        XCTAssertFalse(verifier.verify(stationId: 1, token: token, now: at(10)).ok)
    }

    func testCannotDeriveLaterTokens() {
        let token = tokenFor(master: secrets.master, stationId: 1, at: NOW)
        let later = at(2 * TOLERANCE_SLOTS + 1)
        XCTAssertFalse(v().verify(stationId: 1, token: token, now: later).ok)
        XCTAssertTrue(v().verify(stationId: 1, token: tokenFor(master: secrets.master, stationId: 1, at: later), now: later).ok)
    }

    func testAcrossMidnight() {
        let midnight = Date(timeIntervalSince1970: Double(day + 1) * DAY_SEC)
        let token = tokenFor(master: secrets.master, stationId: 1, at: midnight - 10)
        XCTAssertTrue(v().verify(stationId: 1, token: token, now: midnight + 40).ok)
    }

    func testRejectsForgedOtherStationMissingAndNoAnchor() {
        XCTAssertEqual(v().verify(stationId: 1, token: [1, 2, 3, 4, 5, 6, 7, 8], now: NOW), .invalid)
        XCTAssertEqual(v().verify(stationId: 2, token: tokenFor(master: secrets.master, stationId: 1, at: NOW), now: NOW), .invalid)
        XCTAssertEqual(v().verify(stationId: 1, token: NO_TOKEN, now: NOW), .missing)
        XCTAssertEqual(v().verify(stationId: 9, token: tokenFor(master: secrets.master, stationId: 9, at: NOW), now: NOW), .noAnchor)
        XCTAssertEqual(v().verify(stationId: 1, token: tokenFor(master: secrets.master, stationId: 1, at: NOW), now: NOW + 5 * DAY_SEC), .noAnchor)
    }

    func testVerificationIsFast() {
        let late = ISO8601DateFormatter().date(from: "2027-03-15T23:59:50Z")!
        let t0 = Date()
        XCTAssertTrue(v().verify(stationId: 1, token: tokenFor(master: secrets.master, stationId: 1, at: late), now: late).ok)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.2)
    }
}

final class TrustFileTests: XCTestCase {
    /// 錨點由網頁版（TypeScript）產生：Swift 算出的雜湊鏈必須一模一樣，才能互通
    func testMatchesWebGeneratedTrustJson() throws {
        let store = try loadTrust()
        let s = try XCTUnwrap(store.stations[1])
        XCTAssertEqual(s.publicKey, secrets.publicKey)
        let day = dayOfSlot(slotOf(NOW))
        for d in [s.firstDay, day, s.lastDay] {
            XCTAssertEqual(store.anchor(stationId: 1, day: d), anchorFor(master: secrets.master, stationId: 1, day: d), "day \(d)")
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        XCTAssertEqual(f.string(from: Date(timeIntervalSince1970: Double(s.lastDay) * DAY_SEC)), "2028-12-31")
        XCTAssertEqual(store.expiresDay, s.lastDay)
        XCTAssertNil(store.anchor(stationId: 1, day: s.lastDay + 1))
        XCTAssertNil(store.anchor(stationId: 1, day: s.firstDay - 1))
    }

    func testEveryStationHasTrustData() throws {
        let store = try loadTrust()
        let st = try StationsFile.decode(Data(contentsOf: Bundle.module.url(forResource: "Fixtures/stations", withExtension: "json")!))
        for s in st.stations { XCTAssertNotNil(store.publicKey(stationId: s.stationId), "\(s.stationId)") }
    }

    func testRejectsMalformedFiles() {
        let bad = [
            #"{"version":2,"slotSeconds":30,"stations":[]}"#,
            #"{"version":1,"slotSeconds":60,"stations":[]}"#,
            #"{"version":1,"slotSeconds":30,"stations":[{"stationId":1,"publicKey":"zz","firstDay":1,"anchors":""}]}"#,
            #"{"version":1,"slotSeconds":30,"stations":[{"stationId":1,"publicKey":"\#(String(repeating: "0", count: 64))","firstDay":1,"anchors":"abc"}]}"#,
        ]
        for b in bad { XCTAssertThrowsError(try TrustStore.decode(Data(b.utf8)), b) }
    }
}

final class SignatureTests: XCTestCase {
    private let msg = BroadcastMessage(stationId: 1, platform: 0, seq: 5, body: .template(packVersion: 1, templateId: 10, p1: 2, p2: 0))

    /// 展示私鑰（網頁版存成 PKCS#8）取出的種子，算出的公鑰要與 trust.json 的公鑰相同
    func testDemoKeyPairMatchesWeb() throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: secrets.signingKey)
        XCTAssertEqual(Array(key.publicKey.rawRepresentation), secrets.publicKey)
    }

    func testSignVerifyTamperWrongKey() throws {
        var m = msg
        m.token = tokenFor(master: secrets.master, stationId: 1, at: NOW)
        let payload = try encodeMessage(m)
        let sig = try signMessage(privateKey: secrets.signingKey, message: payload)
        XCTAssertEqual(sig.count, SIGNATURE_BYTES)
        XCTAssertEqual(verifySignature(publicKey: secrets.publicKey, message: payload, signature: sig), .verified)
        var tampered = payload
        tampered[7] ^= 1
        XCTAssertEqual(verifySignature(publicKey: secrets.publicKey, message: tampered, signature: sig), .failed)
        XCTAssertNotEqual(verifySignature(publicKey: [UInt8](repeating: 7, count: 32), message: payload, signature: sig), .verified)
        XCTAssertEqual(verifySignature(publicKey: [1, 2, 3], message: payload, signature: sig), .unsupported)
    }

    func testStationFramesReassembleInAnyOrder() throws {
        let trust = makeTrust([1], firstDay: dayOfSlot(slotOf(NOW)) - 1, days: 3)
        let f = try authenticate(msg, secrets: secrets, at: NOW, withSignature: true)
        let m = try decodeMessage(f.payload)
        XCTAssertTrue(TokenVerifier(trust: trust).verify(stationId: 1, token: m.token, now: NOW).ok)
        XCTAssertEqual(f.signatureFrames.count, SIGNATURE_PARTS)
        let c = SignatureCollector()
        // 順序不固定：先收到簽章片段、後收到訊息
        for frame in f.signatureFrames.reversed() {
            guard case .signature(let p) = try decodePacket(frame) else { return XCTFail("expected signature") }
            XCTAssertNil(c.addPart(p, now: NOW))
        }
        let done = try XCTUnwrap(c.addMessage(stationId: 1, seq: msg.seq, message: f.payload, now: NOW))
        XCTAssertEqual(verifySignature(publicKey: secrets.publicKey, message: done.message, signature: done.signature), .verified)
    }

    func testNormalBroadcastOnlyGetsToken() throws {
        var normal = msg
        normal.body = .template(packVersion: 1, templateId: 3, p1: 0, p2: 0)
        let r = try authenticate(normal, secrets: secrets, at: NOW, withSignature: false)
        XCTAssertTrue(r.signatureFrames.isEmpty)
        XCTAssertEqual(r.payload.count, 16)
    }
}

final class InboxAuthTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func tpl(_ platform: Int, _ seq: Int, _ templateId: Int = 3, _ stationId: Int = 1) -> BroadcastMessage {
        .init(stationId: stationId, platform: platform, seq: seq, body: .template(packVersion: 1, templateId: templateId, p1: 0, p2: 0))
    }

    private func meta(_ q: Double, _ emergency: Bool = false, _ verified: Bool = true) -> ReceiveMeta {
        .init(quality: q, fixed: 0, combined: false, emergency: emergency, verified: verified)
    }

    // 換車站

    func testSwitchesAfterSixtySecondsOfSilence() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        let r = ib.receive(tpl(2, 1, 3, 9), meta: meta(0.8), now: t0 + STATION_SWITCH_SEC + 0.001)
        XCTAssertEqual(r.status, .new)
        XCTAssertEqual(r.switchedFrom, 1)
        XCTAssertEqual(r.announcement?.shown, true)
        XCTAssertEqual(ib.stationId, 9)
        XCTAssertNil(ib.otherStation)
    }

    func testNoSwitchWhileOriginalStationIsActive() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        _ = ib.receive(tpl(1, 2), meta: meta(0.8), now: t0 + 50)
        XCTAssertEqual(ib.receive(tpl(1, 1, 3, 9), meta: meta(0.8), now: t0 + 100).status, .otherStation)
        XCTAssertEqual(ib.stationId, 1)
    }

    func testOtherStationEmergencySwitchesImmediately() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        let r = ib.receive(tpl(0, 5, 10, 9), meta: meta(0.6, true), now: t0 + 1)
        XCTAssertEqual(r.status, .new)
        XCTAssertEqual(r.switchedFrom, 1)
        XCTAssertEqual(r.announcement?.shown, true)
        XCTAssertEqual(ib.stationId, 9)
    }

    func testSwitchClearsPlatformAndDoesNotFlipBack() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.95), now: t0)
        _ = ib.receive(tpl(2, 1, 3, 9), meta: meta(0.5), now: t0 + STATION_SWITCH_SEC + 0.001)
        XCTAssertEqual(ib.currentPlatform(t0 + STATION_SWITCH_SEC + 0.001), 2)
        XCTAssertEqual(ib.receive(tpl(1, 7), meta: meta(0.9), now: t0 + STATION_SWITCH_SEC + 2).status, .otherStation)
        XCTAssertEqual(ib.stationId, 9)
    }

    func testManualSwitch() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        XCTAssertEqual(ib.receive(tpl(1, 1, 3, 9), meta: meta(0.8), now: t0 + 1).status, .otherStation)
        ib.switchStation(9, now: t0 + 2)
        XCTAssertEqual(ib.stationId, 9)
        XCTAssertNil(ib.otherStation)
        XCTAssertEqual(ib.receive(tpl(1, 2, 3, 9), meta: meta(0.8), now: t0 + 3).status, .new)
        XCTAssertEqual(ib.receive(tpl(1, 3), meta: meta(0.8), now: t0 + 4).status, .otherStation)
    }

    // 防偽

    func testUnverifiedNormalHiddenEmergencyShownPending() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        XCTAssertEqual(ib.receive(tpl(1, 2), meta: meta(0.9, false, false), now: t0 + 1).announcement?.shown, false)
        XCTAssertEqual(ib.receive(tpl(0, 3), meta: meta(0.9, false, false), now: t0 + 2).announcement?.shown, false)
        let emg = ib.receive(tpl(0, 4, 10), meta: meta(0.9, true, false), now: t0 + 3).announcement
        XCTAssertEqual(emg?.shown, true)
        XCTAssertEqual(emg?.signature, .pending)
    }

    func testForgedCopyFirstDoesNotSuppressReal() {
        let ib = Inbox()
        _ = ib.receive(tpl(1, 1), meta: meta(0.8), now: t0)
        XCTAssertEqual(ib.receive(tpl(1, 2), meta: meta(0.8, false, false), now: t0 + 1).status, .new)
        let real = ib.receive(tpl(1, 2), meta: meta(0.8), now: t0 + 2)
        XCTAssertEqual(real.status, .new)
        XCTAssertEqual(real.announcement?.shown, true)
    }

    func testUnverifiedNeverLocksSwitchesOrVotesPlatform() {
        let ib = Inbox()
        _ = ib.receive(tpl(2, 1, 3, 9), meta: meta(0.99, false, false), now: t0)
        XCTAssertNil(ib.stationId)
        _ = ib.receive(tpl(1, 2), meta: meta(0.5), now: t0 + 1)
        XCTAssertEqual(ib.stationId, 1)
        _ = ib.receive(tpl(2, 3), meta: meta(0.99, false, false), now: t0 + 2)
        XCTAssertEqual(ib.currentPlatform(t0 + 2), 1)
        // 別站的未驗證緊急廣播：顯示，但不改收
        let r = ib.receive(tpl(0, 4, 10, 9), meta: meta(0.9, true, false), now: t0 + STATION_SWITCH_SEC * 3)
        XCTAssertEqual(r.announcement?.shown, true)
        XCTAssertEqual(ib.stationId, 1)
        XCTAssertEqual(ib.receive(tpl(1, 5, 3, 9), meta: meta(0.9, false, false), now: t0 + STATION_SWITCH_SEC * 3).status, .otherStation)
    }

    func testSignatureStateUpdatesAndExpiry() {
        let ib = Inbox()
        _ = ib.receive(tpl(0, 1, 10), meta: meta(0.9, true), now: t0)
        _ = ib.receive(tpl(0, 2, 11), meta: meta(0.9, true), now: t0 + 1)
        XCTAssertTrue(ib.setSignature(.verified) { $0.msg.seq == 1 })
        XCTAssertTrue(ib.expireSignatures(now: t0 + 1 + SIGNATURE_WAIT_SEC + 0.001))
        let bySeq = { (seq: Int) in ib.history.first { $0.msg.seq == seq }?.signature }
        XCTAssertEqual(bySeq(1), .verified)
        XCTAssertEqual(bySeq(2), .missing)
        // 已驗證的不會被改掉；逾時後收到簽章仍可更新
        XCTAssertFalse(ib.setSignature(.failed) { $0.msg.seq == 1 })
        ib.setSignature(.verified) { $0.msg.seq == 2 }
        XCTAssertEqual(bySeq(2), .verified)
    }
}

/// 站務端產生 → 高頻聲波 → 自動偵測解調 → 協定 v3 → 令牌與簽章驗證 → 收件匣
final class PassengerFlowTests: XCTestCase {
    private let fs = 48000.0
    private let isEmergency = { (m: BroadcastMessage) in m.templateId == 10 }

    private struct Tx {
        let msg: BroadcastMessage
        let amp: Double
        var forged = false
        var signed = false
    }

    /// 與網頁版 scripts/make-e2e-wav.ts 相同的節目：近處月台、遠處月台、偽造（沒有令牌）、有簽章的緊急廣播
    private func program(at t: Date) throws -> [Float] {
        let txs = [
            Tx(msg: .init(stationId: 1, platform: 1, seq: 11, body: .template(packVersion: 1, templateId: 3, p1: 0, p2: 0)), amp: 0.3),
            Tx(msg: .init(stationId: 1, platform: 2, seq: 12, body: .template(packVersion: 1, templateId: 1, p1: 7, p2: 10)), amp: 0.006),
            Tx(msg: .init(stationId: 1, platform: 1, seq: 99, body: .template(packVersion: 1, templateId: 5, p1: 0, p2: 0)), amp: 0.3, forged: true),
            Tx(msg: .init(stationId: 1, platform: 0, seq: 13, body: .template(packVersion: 1, templateId: 10, p1: 2, p2: 0)), amp: 0.3, signed: true),
        ]
        var x = [Float](repeating: 0, count: Int(fs))
        for tx in txs {
            let frames = tx.forged
                ? AuthenticatedFrames(payload: try encodeMessage(tx.msg), signatureFrames: [])
                : try authenticate(tx.msg, secrets: secrets, at: t, withSignature: tx.signed)
            let sig = synthesize(frames.payload.map(Int.init), DEFAULTS, fs: fs, amp: tx.amp)
            for r in 0..<2 {
                x += sig
                if r == 0 {
                    for f in frames.signatureFrames {
                        x += [Float](repeating: 0, count: Int(fs * 0.25))
                        x += synthesize(f.map(Int.init), DEFAULTS, fs: fs, amp: tx.amp)
                    }
                }
                x += [Float](repeating: 0, count: Int(fs * 1.5))
            }
        }
        x += [Float](repeating: 0, count: Int(fs * 2))
        let rng = Rng(2024)
        return x.map { $0 + Float(0.01 * gauss(rng)) }
    }

    /// 送進接收端（與 App 相同：自動偵測、只接受合法的 v3 封包）
    private func receive(_ x: [Float], fs: Double, now: Date, trust: TrustStore) -> PassengerReceiver {
        let p = PassengerReceiver(trust: trust)
        var events: [RxMessage] = []
        let rx = AutoReceiver(fs: fs, opts: .default,
                              onEvent: { if case .message(let m) = $0 { events.append(m) } },
                              accept: { (try? decodePacket($0)) != nil })
        var i = 0
        while i < x.count {
            rx.push(Array(x[i..<min(x.count, i + 4096)]))
            i += 4096
        }
        for m in events {
            _ = try? p.receive(payload: m.payload, quality: m.quality, fixed: m.fixed, combined: m.combined, now: now, isEmergency: isEmergency)
        }
        return p
    }

    private func check(_ p: PassengerReceiver, file: StaticString = #filePath, line: UInt = #line) {
        let h = p.inbox.history
        let shown = h.filter(\.shown).map(\.msg.seq)
        XCTAssertEqual(p.inbox.stationId, 1, file: file, line: line)
        // 偽造的廣播（seq 99）收到但隱藏
        XCTAssertEqual(h.first { $0.msg.seq == 99 }?.meta.verified, false, file: file, line: line)
        XCTAssertFalse(shown.contains(99), file: file, line: line)
        XCTAssertEqual(p.hiddenUnverified, 1, file: file, line: line)
        // 近處第 1 月台與緊急廣播顯示；緊急廣播的簽章已驗證
        XCTAssertTrue(shown.contains(11), file: file, line: line)
        let emg = h.first { $0.msg.seq == 13 }
        XCTAssertEqual(emg?.shown, true, file: file, line: line)
        XCTAssertEqual(emg?.meta.verified, true, file: file, line: line)
        XCTAssertEqual(emg?.signature, .verified, file: file, line: line)
    }

    func testStationToPassengerVerified() throws {
        let trust = try loadTrust()
        let now = Date()
        check(receive(try program(at: now), fs: fs, now: now + 30, trust: trust))
    }

    func testOldRecordingIsRejected() throws {
        // 重播 5 分鐘前的錄音：令牌過期，一般廣播全部隱藏、不鎖定車站；緊急廣播照樣顯示（標示未通過令牌驗證）
        let trust = try loadTrust()
        let now = Date()
        let p = receive(try program(at: now - 300), fs: fs, now: now, trust: trust)
        XCTAssertNil(p.inbox.stationId, "過期的令牌不會鎖定車站")
        XCTAssertFalse(p.inbox.history.contains { $0.shown && !$0.meta.emergency })
        let emg = p.inbox.history.first { $0.msg.seq == 13 }
        XCTAssertEqual(emg?.shown, true)
        XCTAssertEqual(emg?.meta.verified, false)
        // 簽章本身沒有時效（只有令牌有）：重播的緊急廣播內容確實是車站發出的，所以仍顯示已驗證
        XCTAssertEqual(emg?.signature, .verified)
    }

    /// 網頁版站務端實際產生的 WAV（npm run e2e:wav 或站務端「下載 WAV」）：
    /// HB_WAV=檔案路徑 HB_WAV_TIME_MS=產生時間（毫秒） swift test -c release --filter testWebStationWav
    func testWebStationWav() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["HB_WAV"], let ms = env["HB_WAV_TIME_MS"].flatMap(Double.init) else {
            throw XCTSkip("沒有設定 HB_WAV／HB_WAV_TIME_MS")
        }
        let (x, rate) = try readWav(URL(fileURLWithPath: path))
        let trust = try loadTrust()
        check(receive(x, fs: rate, now: Date(timeIntervalSince1970: ms / 1000) + 20, trust: trust))
    }
}

/// 讀取 16-bit PCM WAV（多聲道時取第一聲道）
private func readWav(_ url: URL) throws -> ([Float], Double) {
    let d = [UInt8](try Data(contentsOf: url))
    func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    guard d.count > 44, String(bytes: d[0..<4], encoding: .ascii) == "RIFF" else { throw ProtocolError(description: "不是 WAV") }
    var o = 12
    var channels = 1, rate = 48000, bits = 16
    while o + 8 <= d.count {
        let id = String(bytes: d[o..<(o + 4)], encoding: .ascii)
        let size = u32(o + 4)
        if id == "fmt " {
            channels = u16(o + 10)
            rate = u32(o + 12)
            bits = u16(o + 22)
        } else if id == "data" {
            guard bits == 16 else { throw ProtocolError(description: "只支援 16-bit") }
            let frames = min(size, d.count - o - 8) / (2 * channels)
            let x = (0..<frames).map { i -> Float in
                let v = Int16(bitPattern: UInt16(u16(o + 8 + i * 2 * channels)))
                return Float(v) / 32768
            }
            return (x, Double(rate))
        }
        o += 8 + size + (size & 1)
    }
    throw ProtocolError(description: "找不到 data 區塊")
}
