// 符號判定與重送合併（對應網頁版 src/modem/detectors/index.ts、src/modem/combining.ts）。

import Foundation

// MARK: - 符號判定

/// 一個資料符號的判定結果
public struct SymbolDecision: Sendable {
    /// 判定的 nibble（0～15）
    public let value: Int
    /// 第二可能的 nibble
    public let second: Int
    /// 信心值 = 最大功率 / 第二大功率（≥ 1）
    public let confidence: Double
}

/// 符號判定器（預留給未來 AI 解調器的擴充點）
public protocol SymbolDetector {
    var name: String { get }
    /// 由 16 個資料頻道的功率判定符號
    func decide(_ powers: ArraySlice<Double>) -> SymbolDecision
}

/// 本版實作：取功率最大的頻道，以「最大／第二大」作為軟判決信心值
public struct MaxPowerDetector: SymbolDetector {
    public let name = "max-power"
    public init() {}

    public func decide(_ p: ArraySlice<Double>) -> SymbolDecision {
        let base = p.startIndex
        var b = 0
        var s = -1
        for i in 1..<p.count {
            if p[base + i] > p[base + b] {
                s = b
                b = i
            } else if s < 0 || p[base + i] > p[base + s] {
                s = i
            }
        }
        if s < 0 { s = b == 0 ? 1 : 0 }
        let confidence = p[base + b] / max(p[base + s], 1e-30)
        return SymbolDecision(value: b, second: s, confidence: confidence)
    }
}

public let defaultDetector: SymbolDetector = MaxPowerDetector()

// MARK: - 重送合併

/// 把一組功率正規化成總和 1
public func normalizePowers(_ p: ArraySlice<Double>) -> [Double] {
    var s = 0.0
    for v in p { s += v }
    let inv = 1 / (s + 1e-30)
    return p.map { $0 * inv }
}

public func normalizePowers(_ p: [Double]) -> [Double] { normalizePowers(p[...]) }

/// 把兩次的符號功率（已正規化）逐一相加
public func combineSymbols(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
    let n = min(a.count, b.count)
    var out: [[Double]] = []
    out.reserveCapacity(n)
    for j in 0..<n {
        var s = [Double](repeating: 0, count: a[j].count)
        for i in 0..<s.count { s[i] = a[j][i] + b[j][i] }
        out.append(s)
    }
    return out
}

/// 暫存的失敗封包
struct FailedEntry {
    let d: Demod
    let len: Int?
    let lenSoft: Bool
    let quality: Double
}

/// 失敗封包暫存區：保留時間窗內品質最好的幾個
final class CombiningStore {
    private var entries: [FailedEntry] = []
    private let fs: Double
    private let windowSec: Double
    private let maxEntries: Int

    init(fs: Double, windowSec: Double = NOISE.combineWindowSec, maxEntries: Int = NOISE.combineMaxEntries) {
        self.fs = fs
        self.windowSec = windowSec
        self.maxEntries = maxEntries
    }

    private func expire(_ now: Int) {
        let limit = windowSec * fs
        entries.removeAll { Double(now - $0.d.p) > limit }
    }

    func put(_ e: FailedEntry) {
        if e.quality < NOISE.combineMinQuality { return }
        expire(e.d.p)
        entries.append(e)
        // 與 JS 的穩定排序一致：品質相同時保留原順序
        entries = entries.enumerated().sorted { x, y in
            x.element.quality != y.element.quality ? x.element.quality > y.element.quality : x.offset < y.offset
        }.map(\.element)
        if entries.count > maxEntries { entries.removeLast(entries.count - maxEntries) }
    }

    func candidates(_ now: Int) -> [FailedEntry] {
        expire(now)
        return entries.filter { $0.d.p < now }
    }

    func all() -> [FailedEntry] { entries }

    func remove(_ d: Demod) { entries.removeAll { $0.d === d } }

    var size: Int { entries.count }
}
