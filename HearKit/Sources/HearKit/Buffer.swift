// 接收端共用的環形緩衝區與頻譜快取（對應網頁版 src/modem/buffer.ts）。

import Foundation

/// 以「絕對樣本索引」存取的環形緩衝區；自動偵測的 8 組設定共用同一份。
public final class SampleBuffer {
    public let cap: Int
    public private(set) var buf: [Float]
    /// 已寫入的樣本總數（下一個樣本的絕對索引）
    public private(set) var total = 0

    public init(fs: Double, seconds: Double = RX.bufferSec) {
        cap = Int((fs * seconds).rounded())
        buf = [Float](repeating: 0, count: cap)
    }

    /// 寫入一段樣本，可選擇先經過濾波器
    public func write(_ chunk: UnsafeBufferPointer<Float>, filter: ((Double) -> Double)? = nil) {
        let cap = self.cap
        var w = total % cap
        buf.withUnsafeMutableBufferPointer { b in
            if let filter {
                for v in chunk {
                    b[w] = Float(filter(Double(v)))
                    w += 1
                    if w == cap { w = 0 }
                }
            } else {
                for v in chunk {
                    b[w] = v
                    w += 1
                    if w == cap { w = 0 }
                }
            }
        }
        total += chunk.count
    }

    public func write(_ chunk: [Float], filter: ((Double) -> Double)? = nil) {
        chunk.withUnsafeBufferPointer { write($0, filter: filter) }
    }

    /// 讀出 [start, start + L) 並乘上 Hann 窗；超出已寫入範圍或已被覆蓋的部分補 0。
    public func windowed(_ start: Int, _ L: Int, into out: inout [Float]) {
        let w = hann(L)
        let cap = self.cap
        let total = self.total
        let oldest = total - cap
        var idx = ((start % cap) + cap) % cap
        buf.withUnsafeBufferPointer { b in
            w.withUnsafeBufferPointer { wp in
                out.withUnsafeMutableBufferPointer { o in
                    for i in 0..<L {
                        let a = start + i
                        o[i] = (a >= 0 && a >= oldest && a < total) ? b[idx] * wp[i] : 0
                        idx += 1
                        if idx == cap { idx = 0 }
                    }
                }
            }
        }
    }

    /// 最近 n 個樣本（不加窗；診斷頁的頻譜顯示用）
    public func latest(_ n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        let start = total - n
        var idx = ((start % cap) + cap) % cap
        for i in 0..<n {
            if start + i >= 0 { out[i] = buf[idx] }
            idx += 1
            if idx == cap { idx = 0 }
        }
        return out
    }
}

/// FFT 長度相對於窗長的倍數（補零讓頻率格點更密）
private let FFT_OVERSAMPLE = 1.5

/// 頻譜快取：同一個時間點、同一個窗長的 FFT 只算一次（同符號長度的 4 個頻段共用）
public final class SpectrumCache {
    private final class Group {
        let fft: FFT
        var win: [Float]
        var cache: [Int: [Float]] = [:]
        var order: [Int] = []
        init(n: Int, L: Int) {
            fft = FFT(n)
            win = [Float](repeating: 0, count: L)
        }
    }

    private let buffer: SampleBuffer
    private let fs: Double
    private let maxEntries: Int
    private var groups: [Int: Group] = [:]
    /// 已計算的 FFT 次數
    public private(set) var computed = 0

    public init(buffer: SampleBuffer, fs: Double, maxEntries: Int = 512) {
        self.buffer = buffer
        self.fs = fs
        self.maxEntries = maxEntries
    }

    public func fftSize(_ L: Int) -> Int { nextPow2((Double(L) * FFT_OVERSAMPLE).rounded(.up)) }

    public func binHz(_ L: Int) -> Double { fs / Double(fftSize(L)) }

    /// 結尾在 t、長度 L 的加窗功率譜（長度 nfft/2 + 1）
    public func get(_ t: Int, _ L: Int) -> [Float] {
        let g: Group
        if let hit = groups[L] {
            g = hit
        } else {
            g = Group(n: fftSize(L), L: L)
            groups[L] = g
        }
        if let hit = g.cache[t] { return hit }
        if g.order.count >= maxEntries {
            let old = g.order.removeFirst()
            g.cache[old] = nil
        }
        buffer.windowed(t - L, L, into: &g.win)
        var spec = [Float](repeating: 0, count: g.fft.n / 2 + 1)
        g.win.withUnsafeBufferPointer { w in
            spec.withUnsafeMutableBufferPointer { s in g.fft.powerSpectrum(w, s) }
        }
        computed += 1
        g.cache[t] = spec
        g.order.append(t)
        return spec
    }
}
