// 數據機所有 DSP 參數（對應網頁版 src/modem/config.ts，數值必須保持一致）。
//
// 頻道配置：f(i) = f0 + i × df，i = 0..17
//   i = 0 同步音 A、i = 1 同步音 B、i = 2..17 資料音（代表 0x0～0xF）。

import Foundation

/// 一組調變設定
public struct ModemConfig: Hashable, Codable, Sendable {
    /// 第 0 個頻道（同步音 A）的頻率，Hz
    public var f0: Double
    /// 頻道間距，Hz
    public var df: Double
    /// 符號長度，秒
    public var ts: Double
    /// Reed-Solomon 檢查位元組數
    public var nsym: Int
    /// payload 最大長度（位元組）
    public var maxLen: Int

    public init(f0: Double, df: Double, ts: Double, nsym: Int, maxLen: Int) {
        self.f0 = f0
        self.df = df
        self.ts = ts
        self.nsym = nsym
        self.maxLen = maxLen
    }

    /// 是否為標準模式（否則為穩定模式）
    public var isStandard: Bool { ts == Modes.standard }
    /// 是否為只能手動選用的低頻段
    public var isLowBand: Bool { f0 == lowBandF0 }
}

/// 頻道總數
public let NT = 18
/// 同步音 A、B 的頻道 index
public let SYNC_A = 0
public let SYNC_B = 1
/// 資料音從第幾個頻道開始
public let DATA_BASE = 2
/// 前導碼符號序列
public let PREAMBLE: [Int] = [SYNC_A, SYNC_B, SYNC_A, SYNC_B]
/// 前導碼 + len + ~len 的符號數
public let HEADER_SYMBOLS = PREAMBLE.count + 4

/// 發送端波形參數
public enum Synth {
    /// 每個符號前多少比例的時間用升餘弦滑到新頻率
    public static let glide = 0.15
    /// 封包前後延長音的長度（秒）
    public static let edge = 0.1
    /// 封包前後的靜音（秒）
    public static let pad = 0.03
    public static let defaultAmp = 0.3
    public static let maxAmp = 0.8
}

/// 可選頻段（df 一律 50 Hz）
public struct BandInfo: Sendable {
    public let f0: Double
    public let manualOnly: Bool
    public let recommended: Bool
}

public let BANDS: [BandInfo] = [
    BandInfo(f0: 19500, manualOnly: false, recommended: true),
    BandInfo(f0: 19000, manualOnly: false, recommended: false),
    BandInfo(f0: 18500, manualOnly: false, recommended: false),
    BandInfo(f0: 18000, manualOnly: true, recommended: false),
]
/// 標記為「低頻段」的 f0
public let lowBandF0: Double = 18000

/// 傳輸模式：符號長度（秒）
public enum Modes {
    public static let standard = 0.06
    public static let stable = 0.08
    public static let all = [standard, stable]
}

/// 預設設定：19.5 kHz、50 Hz 間距、標準模式
public let DEFAULTS = ModemConfig(f0: 19500, df: 50, ts: Modes.standard, nsym: 6, maxLen: 48)

/// 自動偵測的候選設定：4 個頻段 × 2 種模式（順序與網頁版相同）
public let CANDIDATES: [ModemConfig] = BANDS.flatMap { b in
    Modes.all.map { ts in
        var c = DEFAULTS
        c.f0 = b.f0
        c.ts = ts
        return c
    }
}

/// 依頻段與模式建立設定
public func makeConfig(_ f0: Double, standard: Bool) -> ModemConfig {
    var c = DEFAULTS
    c.f0 = f0
    c.ts = standard ? Modes.standard : Modes.stable
    return c
}

/// 分段累積的合併方式（見 DSP.swift `segmentedPower`）
public enum AccumMetric: Sendable { case split, egc, coherent, mix }

/// 接收端參數
public enum RX {
    public static let hopDiv = 12.0
    public static let detectWin = 0.75
    public static let threshold = 0.3
    public static let symWinStart = 0.2
    public static let symWinLen = 0.75
    public static let symWinLenAccum = 1.0
    public static let accumSegments = 2
    public static let accumMetric = AccumMetric.mix
    public static let alignRange = 0.25
    public static let alignStep = 0.001
    public static let snrThreshold = 3.0
    public static let snrRatioFloor = 0.12
    public static let snrDominance = 0.5
    public static let margin = 0.3
    public static let bufferSec = 16.0
}

/// 自動偵測
public enum AUTO {
    public static let scanChannels = [0, 1, 3, 7, 11, 15]
    public static let highpassHz = 14500.0
    public static let relockSec = 60.0
}

/// 都卜勒補償
public enum DOPPLER {
    public static let soundSpeed = 343.0
    public static let maxShiftHz = 150.0
    public static let coarseStepHz = 12.0
    public static let fineRangeHz = 18.0
    public static let fineStepHz = 2.0
    public static let trackGain = 0.45
    public static let trackMinConfidence = 2.5
    public static let trackProbeHz = 12.0
}

/// 吵雜環境優化
public enum NOISE {
    public static let erasureReserve = 2
    public static let erasureSteps = [2, 4]
    public static let combineWindowSec = 20.0
    public static let combineMaxEntries = 4
    public static let combineMinQuality = 1.2
    public static let combineMaxJobs = 6
    public static let whitenPercentile = 0.25
}

/// 接收端可開關的優化選項
public struct RxOptions: Hashable, Sendable {
    public var accumulation: Bool
    public var snrDetect: Bool
    public var doppler: Bool
    public var tracking: Bool
    public var erasure: Bool
    public var whitening: Bool
    public var combining: Bool

    public init(
        accumulation: Bool, snrDetect: Bool, doppler: Bool, tracking: Bool,
        erasure: Bool, whitening: Bool, combining: Bool
    ) {
        self.accumulation = accumulation
        self.snrDetect = snrDetect
        self.doppler = doppler
        self.tracking = tracking
        self.erasure = erasure
        self.whitening = whitening
        self.combining = combining
    }

    /// PoC 基準版本：全部關閉
    public static let baseline = RxOptions(
        accumulation: false, snrDetect: false, doppler: false, tracking: false,
        erasure: false, whitening: false, combining: false)
    /// 預設採用的優化
    public static let `default` = RxOptions(
        accumulation: true, snrDetect: true, doppler: true, tracking: true,
        erasure: true, whitening: true, combining: true)
}
