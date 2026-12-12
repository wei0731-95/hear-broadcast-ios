// 乘客端的訊息處理：去重、月台判斷與篩選、車站鎖定（對應網頁版 src/features/rx/inbox.ts）。
//
// - 去重：同一組 (stationId, platform, seq, 內容) 在 30 秒內只顯示一次（站務端會送兩次）。
// - 月台自動判斷：最近 20 秒內訊號品質最高者的月台即「目前所在月台」；只顯示該月台與全站廣播。
// - 全站廣播與緊急廣播一律顯示。
// - 車站：鎖定第一個收到的 stationId；收到其他站的訊號時提示，不顯示內容。

import Foundation

public let DEDUPE_SEC: TimeInterval = 30
public let PLATFORM_WINDOW_SEC: TimeInterval = 20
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

    public init(quality: Double, fixed: Int, combined: Bool, emergency: Bool) {
        self.quality = quality
        self.fixed = fixed
        self.combined = combined
        self.emergency = emergency
    }
}

public struct Announcement: Hashable, Identifiable, Sendable {
    public let id: String
    public let msg: BroadcastMessage
    public let meta: ReceiveMeta
    public let at: Date
    /// 是否顯示在看板上（月台篩選後）
    public let shown: Bool
}

public enum ReceiveStatus: Sendable { case new, duplicate, otherStation }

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

    public init() {}

    private static func fingerprint(_ m: BroadcastMessage) -> String {
        switch m.body {
        case let .template(_, id, p1, p2): "t\(id):\(p1):\(p2)"
        case .text(let s): "x\(s)"
        }
    }

    /// 處理一則解碼成功的訊息
    public func receive(_ msg: BroadcastMessage, meta: ReceiveMeta, now: Date) -> (ReceiveStatus, Announcement?) {
        if stationId == nil { stationId = msg.stationId }
        if msg.stationId != stationId {
            otherStation = msg.stationId
            return (.otherStation, nil)
        }
        if msg.platform > 0 { obs.append((msg.platform, meta.quality, now)) }
        obs.removeAll { now.timeIntervalSince($0.at) > PLATFORM_WINDOW_SEC }

        let key = "\(msg.stationId)/\(msg.platform)/\(msg.seq)/\(Self.fingerprint(msg))"
        seen = seen.filter { now.timeIntervalSince($0.value) <= DEDUPE_SEC }
        if let prev = seen[key], now.timeIntervalSince(prev) <= DEDUPE_SEC { return (.duplicate, nil) }
        seen[key] = now

        let a = Announcement(
            id: "\(key)@\(now.timeIntervalSince1970)", msg: msg, meta: meta, at: now,
            shown: isVisible(msg, meta: meta, now: now))
        history.insert(a, at: 0)
        if history.count > HISTORY_LIMIT { history.removeLast(history.count - HISTORY_LIMIT) }
        return (.new, a)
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
        if meta.emergency || msg.platform == 0 { return true }
        guard let p = currentPlatform(now) else { return true }
        return p == msg.platform
    }

    public func reset() {
        stationId = nil
        otherStation = nil
        history = []
        seen = [:]
        obs = []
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
