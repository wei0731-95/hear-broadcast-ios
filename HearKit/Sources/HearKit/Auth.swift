// 廣播防偽（對應網頁版 src/auth/）：時間槽令牌（所有廣播）＋ Ed25519 數位簽章（緊急廣播）。
//
// 時間槽令牌（雜湊鏈）：時間切成 30 秒，每個車站每天一條鏈：
//   x₀ = 當天種子（由站務端的秘密 master 產生）、xₙ₊₁ = H(xₙ)、錨點 = x_N（N = 一天的時間槽數 2880）
//   第 j 個時間槽的令牌 = x_{N−1−j}，所以 H^{j+1}(令牌) = 錨點。
// 錨點放在公開的 trust.json；手機從令牌往下雜湊，對到錨點就代表令牌是真的。容許時鐘相差 ±90 秒。
// 擋得住偽造新廣播、重播 90 秒以前的錄音；擋不住「在現場聽到真廣播後 90 秒內換掉內容」，
// 所以緊急廣播另外加送 Ed25519 簽章（手機上只有公鑰）。
//
// iOS 用 CryptoKit 驗證 Ed25519（iOS 13 起內建），不需要網頁版的 WebCrypto。

import CryptoKit
import Foundation

// MARK: - 時間槽

/// 時間槽長度（秒）
public let SLOT_SEC = 30
/// 一天的時間槽數（一條雜湊鏈的長度）
public let SLOTS_PER_DAY = 86_400 / SLOT_SEC
/// 容許站務端與手機時鐘相差幾個時間槽（±90 秒）；同時也是錄音重播的有效期限
public let TOLERANCE_SLOTS = 3

private func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

/// 時間 → 時間槽編號（UTC，從 1970 年起算）
public func slotOf(_ t: Date) -> Int {
    let ms = Int((t.timeIntervalSince1970 * 1000).rounded(.down))
    return floorDiv(ms, SLOT_SEC * 1000)
}

/// 時間槽 → 日編號
public func dayOfSlot(_ slot: Int) -> Int { floorDiv(slot, SLOTS_PER_DAY) }

// MARK: - 雜湊鏈

private let CHAIN_TAG = Array("HB3-chain".utf8)
private let SEED_TAG = Array("HB3-seed".utf8)

private func u32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }

private func sha256Prefix(_ parts: [[UInt8]]) -> [UInt8] {
    var h = SHA256()
    for p in parts { h.update(data: p) }
    return Array(h.finalize().prefix(TOKEN_BYTES))
}

/// 雜湊鏈的一步（含車站與日期，不同車站、不同天的鏈互不相干）
public func chainStep(_ stationId: Int, _ day: Int, _ x: [UInt8]) -> [UInt8] {
    sha256Prefix([CHAIN_TAG, [UInt8(stationId & 255)], u32(day), x])
}

/// 某車站某天的種子（只有站務端算得出來）
public func daySeed(_ master: [UInt8], _ stationId: Int, _ day: Int) -> [UInt8] {
    sha256Prefix([SEED_TAG, master, [UInt8(stationId & 255)], u32(day)])
}

private func iterate(_ stationId: Int, _ day: Int, _ x: [UInt8], _ times: Int) -> [UInt8] {
    var x = x
    for _ in 0..<times { x = chainStep(stationId, day, x) }
    return x
}

/// 站務端：某個時間點要附加的令牌
public func tokenFor(master: [UInt8], stationId: Int, at t: Date) -> [UInt8] {
    let slot = slotOf(t)
    let day = dayOfSlot(slot)
    let j = slot - day * SLOTS_PER_DAY
    return iterate(stationId, day, daySeed(master, stationId, day), SLOTS_PER_DAY - 1 - j)
}

/// 公開的錨點（產生 trust.json 用）
public func anchorFor(master: [UInt8], stationId: Int, day: Int) -> [UInt8] {
    iterate(stationId, day, daySeed(master, stationId, day), SLOTS_PER_DAY)
}

// MARK: - 令牌驗證（乘客端）

public enum TokenResult: Equatable, Sendable {
    case ok(slot: Int)
    /// 封包沒有令牌
    case missing
    /// 信任資料沒有涵蓋這個車站或日期（資料過期或手機時間錯很多）
    case noAnchor
    /// 令牌不對或已過期
    case invalid

    public var ok: Bool { if case .ok = self { true } else { false } }
}

/// 乘客端：驗證時間槽令牌
public final class TokenVerifier {
    private let trust: TrustStore
    private let tolerance: Int
    /// 驗證過的令牌 → 時間槽（同一個時間槽的其他廣播、重送都不必再算一次）
    private var cache: [String: Int] = [:]

    public init(trust: TrustStore, tolerance: Int = TOLERANCE_SLOTS) {
        self.trust = trust
        self.tolerance = tolerance
    }

    public func verify(stationId: Int, token: [UInt8], now: Date) -> TokenResult {
        if token.count != TOKEN_BYTES || token.allSatisfy({ $0 == 0 }) { return .missing }
        let nowSlot = slotOf(now)
        let lo = nowSlot - tolerance
        let hi = nowSlot + tolerance
        let key = "\(stationId):\(toHex(token))"
        if let cached = cache[key] { return cached >= lo && cached <= hi ? .ok(slot: cached) : .invalid }

        var anyAnchor = false
        for day in dayOfSlot(lo)...dayOfSlot(hi) {
            guard let anchor = trust.anchor(stationId: stationId, day: day) else { continue }
            anyAnchor = true
            let base = day * SLOTS_PER_DAY
            let jmin = max(lo - base, 0)
            let jmax = min(hi - base, SLOTS_PER_DAY - 1)
            guard jmax >= 0 else { continue }
            var x = token
            for k in 1...(jmax + 1) {
                x = chainStep(stationId, day, x)
                if k - 1 >= jmin && x == anchor {
                    let slot = base + k - 1
                    if cache.count > 256 { cache.removeAll() }
                    cache[key] = slot
                    return .ok(slot: slot)
                }
            }
        }
        return anyAnchor ? .invalid : .noAnchor
    }
}

// MARK: - 信任資料（trust.json）

/// 乘客端的信任資料：每個車站的 Ed25519 公鑰，以及一段日期範圍內每天的雜湊鏈錨點。
/// 網頁版用 `npm run trust` 產生 public/data/trust.json；錨點用完前要重新產生並部署。
public struct TrustStore: Sendable, Equatable {
    public struct Station: Sendable, Equatable {
        public let stationId: Int
        /// Ed25519 公鑰（32 bytes）
        public let publicKey: [UInt8]
        /// anchors 第一個錨點的日編號（UTC，從 1970-01-01 起算）
        public let firstDay: Int
        /// 每天 8 bytes 的錨點依序串接
        public let anchors: [UInt8]

        public var lastDay: Int { firstDay + anchors.count / TOKEN_BYTES - 1 }

        public init(stationId: Int, publicKey: [UInt8], firstDay: Int, anchors: [UInt8]) {
            self.stationId = stationId
            self.publicKey = publicKey
            self.firstDay = firstDay
            self.anchors = anchors
        }
    }

    public let stations: [Int: Station]

    public init(stations: [Station]) {
        self.stations = Dictionary(stations.map { ($0.stationId, $0) }, uniquingKeysWith: { _, b in b })
    }

    /// 空的信任資料（讀取失敗時使用：所有廣播都無法驗證）
    public static let empty = TrustStore(stations: [])

    private struct File: Decodable {
        struct Entry: Decodable {
            let stationId: Int
            let publicKey: String
            let firstDay: Int
            let anchors: String
        }
        let version: Int
        let slotSeconds: Int
        let stations: [Entry]
    }

    /// 讀取 trust.json（格式與網頁版 src/auth/trust.ts 的 schema 相同）
    public static func decode(_ data: Data) throws -> TrustStore {
        let f = try JSONDecoder().decode(File.self, from: data)
        guard f.version == 1 else { throw ProtocolError(description: "trust.json 版本 \(f.version) 不支援") }
        guard f.slotSeconds == SLOT_SEC else { throw ProtocolError(description: "trust.json 的時間槽長度不符") }
        return TrustStore(stations: try f.stations.map { e in
            guard (0...255).contains(e.stationId), e.firstDay >= 0,
                  let key = fromHex(e.publicKey), key.count == 32,
                  let anchors = fromHex(e.anchors), anchors.count % TOKEN_BYTES == 0
            else { throw ProtocolError(description: "trust.json 車站 \(e.stationId) 的資料格式錯誤") }
            return Station(stationId: e.stationId, publicKey: key, firstDay: e.firstDay, anchors: anchors)
        })
    }

    public func anchor(stationId: Int, day: Int) -> [UInt8]? {
        guard let s = stations[stationId] else { return nil }
        let i = day - s.firstDay
        guard i >= 0, (i + 1) * TOKEN_BYTES <= s.anchors.count else { return nil }
        return Array(s.anchors[(i * TOKEN_BYTES)..<((i + 1) * TOKEN_BYTES)])
    }

    public func publicKey(stationId: Int) -> [UInt8]? { stations[stationId]?.publicKey }

    /// 所有車站的錨點都涵蓋到哪一天（取最早到期者；沒有資料時為 nil）
    public var expiresDay: Int? { stations.values.map(\.lastDay).min() }

    /// 錨點到期日（UTC 當天結束前有效）
    public var expiresAt: Date? {
        expiresDay.map { Date(timeIntervalSince1970: TimeInterval(($0 + 1) * 86_400)) }
    }
}

// MARK: - Ed25519 簽章

private let SIG_TAG = Array("HB3-sig".utf8)
public let SIGNATURE_BYTES = 64

/// 簽章的對象：固定前綴＋整個訊息封包（含令牌）
private func signedBytes(_ message: [UInt8]) -> [UInt8] { SIG_TAG + message }

public enum SignatureCheck: Sendable {
    case verified
    case failed
    /// 公鑰無法使用
    case unsupported
}

/// 乘客端：用公鑰（32 bytes）驗證緊急廣播的簽章
public func verifySignature(publicKey: [UInt8], message: [UInt8], signature: [UInt8]) -> SignatureCheck {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return .unsupported }
    return key.isValidSignature(signature, for: signedBytes(message)) ? .verified : .failed
}

/// 站務端：用私鑰（32 bytes 的種子）簽署訊息封包
public func signMessage(privateKey: [UInt8], message: [UInt8]) throws -> [UInt8] {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey)
    return Array(try key.signature(for: signedBytes(message)))
}

/// 收集同一則緊急廣播的訊息封包與簽章片段（以車站＋seq 對應），收齊時回傳。
/// 訊息與簽章到達的順序不固定：漏收第一次的訊息時，可能要等重送才湊齊。
public final class SignatureCollector {
    public struct Complete: Sendable {
        public let message: [UInt8]
        public let signature: [UInt8]
    }

    private struct Entry {
        var message: [UInt8]?
        var parts: [[UInt8]?] = Array(repeating: nil, count: SIGNATURE_PARTS)
        let at: Date
    }

    private var items: [String: Entry] = [:]

    public init() {}

    private func key(_ stationId: Int, _ seq: Int) -> String { "\(stationId)/\(seq)" }

    private func entry(_ k: String, _ now: Date) -> Entry {
        if let e = items[k] { return e }
        // seq 會循環使用；太舊的項目丟掉
        items = items.filter { now.timeIntervalSince($0.value.at) <= 120 }
        return Entry(at: now)
    }

    private func complete(_ k: String, _ e: Entry) -> Complete? {
        guard let message = e.message, e.parts.allSatisfy({ $0 != nil }) else {
            items[k] = e
            return nil
        }
        items[k] = nil
        return Complete(message: message, signature: e.parts.flatMap { $0! })
    }

    public func addMessage(stationId: Int, seq: Int, message: [UInt8], now: Date) -> Complete? {
        let k = key(stationId, seq)
        var e = entry(k, now)
        e.message = message
        return complete(k, e)
    }

    public func addPart(_ p: SignaturePart, now: Date) -> Complete? {
        let k = key(p.stationId, p.seq)
        var e = entry(k, now)
        e.parts[p.part] = p.data
        return complete(k, e)
    }
}

// MARK: - 站務端（示範模式、測試用）

public struct StationSecrets: Sendable {
    /// 雜湊鏈的 master（32 bytes）
    public let master: [UInt8]
    /// Ed25519 私鑰（32 bytes 的種子）
    public let signingKey: [UInt8]
    /// Ed25519 公鑰（32 bytes，放進 trust.json）
    public let publicKey: [UInt8]
}

/// ⚠ 展示用金鑰：與網頁版 src/auth/demoKeys.ts 相同，寫在公開的程式碼裡，任何人都拿得到，
/// 所以「不具真正的防偽效果」。只用在示範模式與測試；正式上線前網頁版要換新金鑰並重新產生 trust.json，
/// App 內建的 trust.json 也要一起更新。
public enum DemoKeys {
    public static let secrets = StationSecrets(
        master: fromHex("faf744364ccb3ac241e50cc0980f125a657e32d7c18dd0ca2ec8c98ee4541aba")!,
        // 網頁版存的是 PKCS#8（302e020100300506032b657004220420 + 種子），這裡只取最後 32 bytes 的種子
        signingKey: fromHex("5ff19b9e8a1785f8da88a85ef6cad569211055b9809e1612e8bafd36c2e87ab7")!,
        publicKey: fromHex("81bb9d3ba8591d3d0f3b2e2e5a5fa91e1952539361d8450349d1c69cadd02ece")!)
}

public struct AuthenticatedFrames: Sendable {
    /// 加上令牌的訊息封包
    public let payload: [UInt8]
    /// 緊急廣播的簽章片段封包（一般廣播為空）
    public let signatureFrames: [[UInt8]]

    public init(payload: [UInt8], signatureFrames: [[UInt8]]) {
        self.payload = payload
        self.signatureFrames = signatureFrames
    }
}

/// 站務端：在播出的那一刻替訊息加上時間槽令牌；緊急廣播另外產生簽章片段（對應 src/auth/station.ts）
public func authenticate(_ msg: BroadcastMessage, secrets: StationSecrets, at t: Date, withSignature: Bool) throws -> AuthenticatedFrames {
    var m = msg
    m.token = tokenFor(master: secrets.master, stationId: msg.stationId, at: t)
    let payload = try encodeMessage(m)
    guard withSignature else { return .init(payload: payload, signatureFrames: []) }
    let sig = try signMessage(privateKey: secrets.signingKey, message: payload)
    let frames = try (0..<SIGNATURE_PARTS).map { part in
        try encodeSignaturePart(.init(
            stationId: msg.stationId, seq: msg.seq, part: part,
            data: Array(sig[(part * SIGNATURE_PART_BYTES)..<((part + 1) * SIGNATURE_PART_BYTES)])))
    }
    return .init(payload: payload, signatureFrames: frames)
}

// MARK: - hex

public func toHex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

/// 小寫或大寫 hex → bytes；格式錯誤回傳 nil
public func fromHex(_ s: String) -> [UInt8]? {
    let c = Array(s.utf8)
    guard c.count % 2 == 0 else { return nil }
    func nib(_ x: UInt8) -> UInt8? {
        switch x {
        case 48...57: x - 48
        case 97...102: x - 87
        case 65...70: x - 55
        default: nil
        }
    }
    var out = [UInt8]()
    out.reserveCapacity(c.count / 2)
    var i = 0
    while i < c.count {
        guard let h = nib(c[i]), let l = nib(c[i + 1]) else { return nil }
        out.append(h << 4 | l)
        i += 2
    }
    return out
}
