// 都卜勒補償工具（對應網頁版 src/modem/doppler.ts）。
// 乘客以徑向速度 v 移動時，收到的訊號是 r(t) = s(α t)，α = 1 + v / c：所有頻率乘 α、時間軸除以 α。

import Foundation

/// 速度（m/s，靠近為正）對應的伸縮比例 α
public func dopplerFactor(_ v: Double) -> Double { 1 + v / DOPPLER.soundSpeed }

/// 頻偏（Hz，於參考頻率 fRef）換算成 α
@inline(__always) public func offsetToAlpha(_ offsetHz: Double, _ fRef: Double) -> Double { 1 + offsetHz / fRef }

/// 頻偏搜尋表：每個候選頻偏下，各頻道對應的 FFT bin
public struct OffsetTable {
    public let offsets: [Double]
    /// bins[o * nIdx + j] = 頻偏 o 時第 j 個頻道的 bin
    public let bins: [Int]
    public let nIdx: Int
}

public func buildOffsetTable(_ freqs: [Double], binHz: Double, maxShiftHz: Double, fRef: Double) -> OffsetTable {
    let step = min(binHz, DOPPLER.coarseStepHz)
    let n = Int((maxShiftHz / step).rounded(.down))
    let offsets = (-n...n).map { Double($0) * step }
    let nIdx = freqs.count
    var bins = [Int](repeating: 0, count: offsets.count * nIdx)
    for o in 0..<offsets.count {
        let alpha = offsetToAlpha(offsets[o], fRef)
        for j in 0..<nIdx { bins[o * nIdx + j] = jsRound(freqs[j] * alpha / binHz) }
    }
    return OffsetTable(offsets: offsets, bins: bins, nIdx: nIdx)
}

/// 三點拋物線內插（以對數計算），回傳峰值相對於中點的位置（−1～1，單位為探測間距）
public func parabolicPeak(_ pm: Double, _ p0: Double, _ pp: Double) -> Double {
    let a = log(pm + 1e-30)
    let b = log(p0 + 1e-30)
    let c = log(pp + 1e-30)
    let den = a - 2 * b + c
    if den >= 0 { return 0 }
    let d = 0.5 * (a - c) / den
    return max(-1, min(1, d))
}

/// 與 JavaScript Math.round 相同（.5 一律往 +∞）
@inline(__always) public func jsRound(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
