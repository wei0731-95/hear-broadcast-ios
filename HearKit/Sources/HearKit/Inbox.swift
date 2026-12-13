// 乘客端的訊息處理：去重、月台判斷與篩選、車站鎖定與切換、防偽規則（對應網頁版 src/features/rx/inbox.ts）。
//
// - 去重：同一組 (stationId, platform, seq, 內容) 在 30 秒內只顯示一次（站務端會送兩次）。
//   比對內容是因為同一站可能有兩台站務筆電，各自的 seq 可能剛好相同。
// - 月台自動判斷：最近 20 秒內訊號品質最高者的月台即「目前所在月台」；只顯示該月台與全站廣播。
// - 全站廣播與緊急廣播一律顯示。
// - 車站：鎖定第一個收到的 stationId；收到其他站的訊號時先提示、不顯示內容。
//   原車站已經 60 秒沒有任何廣播（乘客搭車到了下一站），或收到的是緊急廣播（聽得到就代表人在那裡）時，
//   自動改收新車站；乘客也可以手動改收。
// - 防偽：沒通過令牌驗證的一般廣播不顯示；緊急廣播一律顯示，但標示驗證狀態（數位簽章另外驗證）。
//   未驗證的訊息不會鎖定或切換車站、不納入月台判斷，也不會讓之後到達的真廣播被當成重複而略過。

import Foundation

public let DEDUPE_SEC: TimeInterval = 30
public let PLATFORM_WINDOW_SEC: TimeInterval = 20
/// 原車站超過這段時間沒有任何廣播，又收到別的車站時，自動改收新車站
public let STATION_SWITCH_SEC: TimeInterval = 60
/// 等簽章多久之後視為沒收到
public let SIGNATURE_WAIT_SEC: TimeInterval = 40
public let HISTORY_LIMIT = 200

public struct ReceiveMeta: Hashable, Codable, Sendable {
    /// 訊號品質（0～1）
    public var quality: Double
    /// RS 修正的位元組數
    public var fixed: Int
    /// 是否靠重送合併解出
    public var combined: Bool
    /// 是否為緊急類模板
    public var emergency: Bool
    /// 時間槽令牌是否驗證通過
    public var verified: Bool

    public init(quality: Double, fixed: Int, combined: Bool, emergency: Bool, verified: Bool) {
        self.quality = quality
        self.fixed = fixed
        self.combined = combined
        self.emergency = emergency
        self.verified = verified
    }
}

/// 緊急廣播的數位簽章狀態
public enum SignatureState: String, Codable, Sendable {
    /// 等待簽章
    case pending
    case verified
    case failed
    /// 逾時沒收到簽章
    case missing
    /// 這支手機無法驗證（沒有這個車站的公鑰）
    case unavailable
}

public struct Announcement: Hashable, Identifiable, Sendable {
    public let id: String
    public let msg: BroadcastMessage
    public let meta: ReceiveMeta
    public let at: Date
    /// 是否顯示在看板上（月台篩選後）
    public let shown: Bool
    /// 緊急廣播的數位簽章狀態（一般廣播為 nil）
    public internal(set) var signature: SignatureState?

    /// 要不要標示「未驗證」：簽章失敗，或令牌與簽章都沒有通過（與網頁版的紀錄標示相同）
    public var unverified: Bool { Self.isUnverified(verified: meta.verified, signature: signature) }

    public static func isUnverified(verified: Bool, signature: SignatureState?) -> Bool {
        signature == .failed || !(verified || signature == .verified)
    }
}

public enum ReceiveStatus: Sendable { case new, duplicate, otherStation }

public struct ReceiveResult: Sendable {
    public let status: ReceiveStatus
    public let announcement: Announcement?
    /// 這則訊息讓接收端自動改收另一個車站時，原本的車站 id
    public var switchedFrom: Int?
}

public enum PlatformMode: String, Codable, Sendable { case auto, manual }

public final class Inbox {
    public private(set) var stationId: Int?
    public private(set) var platformMode: PlatformMode = .auto
    public private(set) var manualPlatform = 1
    /// 本次接收的所有廣播（新的在前）
    public private(set) var history: [Announcement] = []
    /// 最近一次收到的其他車站 id
    public private(set) var otherStation: Int?

    private var seen: [String: Date] = [:]
    private var obs: [(platform: Int, quality: Double, at: Date)] = []
    /// 最近一次收到鎖定車站（已驗證）訊息的時間
    private var lastHeard: Date?

    public init() {}

    private static func fingerprint(_ m: BroadcastMessage) -> String {
        switch m.body {
        case let .template(_, id, p1, p2): "t\(id):\(p1):\(p2)"
        case .text(let s): "x\(s)"
        }
    }

    /// 處理一則解碼成功的訊息
    public func receive(_ msg: BroadcastMessage, meta: ReceiveMeta, now: Date) -> ReceiveResult {
        var switchedFrom: Int?
        if !meta.verified {
            // 未驗證：不影響車站鎖定；別站的一般廣播照舊只提示
            if let sid = stationId, msg.stationId != sid, !meta.emergency {
                otherStation = msg.stationId
                return .init(status: .otherStation, announcement: nil)
            }
        } else if stationId == nil {
            stationId = msg.stationId
        } else if msg.stationId != stationId {
            let quiet = lastHeard.map { now.timeIntervalSince($0) >= STATION_SWITCH_SEC } ?? true
            if !meta.emergency && !quiet {
                otherStation = msg.stationId
                return .init(status: .otherStation, announcement: nil)
            }
            switchedFrom = stationId
            switchStation(msg.stationId, now: now)
        }
        if meta.verified {
            lastHeard = now
            // 月台觀測：重複的第二次傳送也算，品質資訊越多判斷越準
            if msg.platform > 0 { obs.append((msg.platform, meta.quality, now)) }
        }
        obs.removeAll { now.timeIntervalSince($0.at) > PLATFORM_WINDOW_SEC }

        // 驗證與否分開去重：偽造的副本先到，也不會讓真的廣播被當成重複
        let key = "\(msg.stationId)/\(msg.platform)/\(msg.seq)/\(Self.fingerprint(msg))/\(meta.verified ? "v" : "u")"
        seen = seen.filter { now.timeIntervalSince($0.value) <= DEDUPE_SEC }
        if let prev = seen[key], now.timeIntervalSince(prev) <= DEDUPE_SEC { return .init(status: .duplicate, announcement: nil) }
        seen[key] = now

        let a = Announcement(
            id: "\(key)@\(now.timeIntervalSince1970)", msg: msg, meta: meta, at: now,
            shown: isVisible(msg, meta: meta, now: now),
            signature: meta.emergency ? .pending : nil)
        history.insert(a, at: 0)
        if history.count > HISTORY_LIMIT { history.removeLast(history.count - HISTORY_LIMIT) }
        return .init(status: .new, announcement: a, switchedFrom: switchedFrom)
    }

    /// 改收另一個車站（自動切換，或乘客按「改收這個車站」）。
    /// 月台觀測屬於舊車站，一併清除；去重鍵含 stationId，不需要清。歷史紀錄保留。
    public func switchStation(_ id: Int, now: Date) {
        if stationId == id { return }
        stationId = id
        otherStation = nil
        obs = []
        // 視為剛收到新車站：原車站的零星訊號要再安靜 60 秒才會切回去，避免來回切換
        lastHeard = now
    }

    public func setPlatformMode(_ mode: PlatformMode, manualPlatform: Int) {
        platformMode = mode
        self.manualPlatform = manualPlatform
    }

    /// 目前判斷的月台（自動：最近 20 秒品質最高者；沒有資料時為 nil）
    public func currentPlatform(_ now: Date) -> Int? {
        if platformMode == .manual { return manualPlatform }
        var best: (platform: Int, quality: Double, at: Date)?
        for o in obs where now.timeIntervalSince(o.at) <= PLATFORM_WINDOW_SEC {
            if best == nil || o.quality > best!.quality { best = o }
        }
        return best?.platform
    }

    /// 這則訊息是否應該顯示
    public func isVisible(_ msg: BroadcastMessage, meta: ReceiveMeta, now: Date) -> Bool {
        if meta.emergency { return true }
        if !meta.verified { return false }
        if msg.platform == 0 { return true }
        guard let p = currentPlatform(now) else { return true }
        return p == msg.platform
    }

    /// 更新緊急廣播的簽章狀態（match 選出要更新的廣播）；有更新時回傳 true。已驗證的不會再被改掉。
    @discardableResult
    public func setSignature(_ state: SignatureState, where match: (Announcement) -> Bool) -> Bool {
        var changed = false
        for i in history.indices {
            guard let s = history[i].signature, s != .verified, match(history[i]) else { continue }
            history[i].signature = state
            changed = true
        }
        return changed
    }

    /// 等太久還沒收到簽章的緊急廣播標成 missing
    @discardableResult
    public func expireSignatures(now: Date) -> Bool {
        setSignature(.missing) { $0.signature == .pending && now.timeIntervalSince($0.at) > SIGNATURE_WAIT_SEC }
    }

    public func reset() {
        stationId = nil
        otherStation = nil
        history = []
        seen = [:]
        obs = []
        lastHeard = nil
    }
}

// MARK: - 頻段建議（診斷頁）

public struct BandMeasurement: Hashable, Sendable {
    public let freq: Double
    public let levelDb: Double
    public let noiseDb: Double

    public init(freq: Double, levelDb: Double, noiseDb: Double) {
        self.freq = freq
        self.levelDb = levelDb
        self.noiseDb = noiseDb
    }
}

public struct ChannelAdvice: Sendable {
    public struct Band: Hashable, Sendable {
        public let f0: Double
        public let ok: Bool
        public let worstMarginDb: Double
    }
    /// 建議的 f0；nil = 沒有任何頻段可用
    public let f0: Double?
    public let bands: [Band]
    public let minMarginDb: Double
}

/// 4 個可選頻段中，整個頻段的接收強度都高於噪音 15 dB 以上的最高者（對應 SweepRuleAdvisor）
public func adviseBand(_ m: [BandMeasurement], df: Double = DEFAULTS.df, minMarginDb: Double = 15) -> ChannelAdvice {
    let bands = BANDS.map { b -> ChannelAdvice.Band in
        let lo = b.f0 - 125
        let hi = b.f0 + 17 * df + 125
        let inBand = m.filter { $0.freq >= lo && $0.freq <= hi }
        let worst = inBand.isEmpty ? -Double.infinity : inBand.map { $0.levelDb - $0.noiseDb }.min()!
        return .init(f0: b.f0, ok: !inBand.isEmpty && worst >= minMarginDb, worstMarginDb: worst)
    }
    return ChannelAdvice(f0: bands.first(where: \.ok)?.f0, bands: bands, minMarginDb: minMarginDb)
}
