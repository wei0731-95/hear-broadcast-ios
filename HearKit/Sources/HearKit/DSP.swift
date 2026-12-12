// 基礎訊號處理：Hann 窗、Goertzel、分段累積功率、FFT（Accelerate vDSP）、Biquad 濾波器。
// 對應網頁版 src/modem/dsp.ts。

import Accelerate
import Foundation

private var hannCache: [Int: [Float]] = [:]
private let hannLock = NSLock()

/// 長度 L 的 Hann 窗（快取）
public func hann(_ L: Int) -> [Float] {
    hannLock.lock()
    defer { hannLock.unlock() }
    if let w = hannCache[L] { return w }
    var w = [Float](repeating: 0, count: L)
    let d = Double(L - 1)
    for i in 0..<L { w[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / d)) }
    hannCache[L] = w
    return w
}

/// Goertzel 係數：2cos(2πf/fs)
@inline(__always) public func goertzelCoef(_ f: Double, _ fs: Double) -> Double { 2 * cos(2 * Double.pi * f / fs) }

/// Goertzel：單一頻率的 |X(f)|²（未正規化）
public func goertzel(_ x: UnsafeBufferPointer<Float>, _ coef: Double) -> Double {
    var s1 = 0.0
    var s2 = 0.0
    for v in x {
        let s0 = Double(v) + coef * s1 - s2
        s2 = s1
        s1 = s0
    }
    return s1 * s1 + s2 * s2 - coef * s1 * s2
}

public func goertzel(_ x: [Float], _ coef: Double) -> Double {
    x.withUnsafeBufferPointer { goertzel($0, coef) }
}

/// 分段 Goertzel：把 x 切成 segs 段，依 metric 合併各段在角頻率 w（rad/樣本）的功率。
public func segmentedPower(_ x: UnsafeBufferPointer<Float>, _ w: Double, _ segs: Int, _ metric: AccumMetric) -> Double {
    let c = cos(w)
    let coef = 2 * c
    if segs <= 1 { return goertzel(x, coef) }
    let sn = sin(w)
    let L = x.count / segs
    let rc = cos(w * Double(L))
    let rs = sin(w * Double(L))
    var sumP = 0.0
    var sumA = 0.0
    var Yr = 0.0
    var Yi = 0.0
    for m in 0..<segs {
        var s1 = 0.0
        var s2 = 0.0
        var i = m * L
        let e = i + L
        while i < e {
            let s0 = Double(x[i]) + coef * s1 - s2
            s2 = s1
            s1 = s0
            i += 1
        }
        let yr = s1 - c * s2
        let yi = sn * s2
        let p = yr * yr + yi * yi
        sumP += p
        sumA += p.squareRoot()
        let t = Yr * rc - Yi * rs + yr
        Yi = Yr * rs + Yi * rc + yi
        Yr = t
    }
    switch metric {
    case .split: return sumP
    case .egc: return sumA * sumA
    case .mix: return (Yr * Yr + Yi * Yi + sumA * sumA) / 2
    case .coherent: return Yr * Yr + Yi * Yi
    }
}

/// 大於等於 x 的最小 2 的次方
public func nextPow2(_ x: Double) -> Int {
    Int(pow(2.0, ceil(log2(max(1, x)))))
}

/// 實數 FFT 的功率譜（vDSP）。輸出與網頁版相同的尺度：|X[k]|²，k = 0..n/2。
public final class FFT {
    public let n: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var re: [Float]
    private var im: [Float]

    public init(_ n: Int) {
        precondition(n & (n - 1) == 0, "FFT 長度必須是 2 的次方")
        self.n = n
        log2n = vDSP_Length(log2(Double(n)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        re = [Float](repeating: 0, count: n / 2)
        im = [Float](repeating: 0, count: n / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// 輸入不足 n 時補零；out 長度須為 n/2 + 1
    public func powerSpectrum(_ x: UnsafeBufferPointer<Float>, _ out: UnsafeMutableBufferPointer<Float>) {
        let half = n / 2
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                // 交錯（偶數→實部、奇數→虛部），補零
                for k in 0..<half {
                    let a = 2 * k
                    rp[k] = a < x.count ? x[a] : 0
                    ip[k] = a + 1 < x.count ? x[a + 1] : 0
                }
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // vDSP 的結果是 2·X[k]；DC 在 realp[0]、Nyquist 在 imagp[0]
                let dc = rp[0] * 0.5
                let ny = ip[0] * 0.5
                out[0] = dc * dc
                out[half] = ny * ny
                for k in 1..<half {
                    let r = rp[k] * 0.5
                    let i = ip[k] * 0.5
                    out[k] = r * r + i * i
                }
            }
        }
    }
}

/// Biquad 濾波器（Direct Form I）
public final class Biquad {
    private let b0, b1, b2, a1, a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    @inline(__always) public func process(_ v: Double) -> Double {
        let y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1
        x1 = v
        y2 = y1
        y1 = y
        return y
    }

    /// 二階 Butterworth 高通（RBJ Audio EQ Cookbook）
    public static func highpass(fs: Double, fc: Double, q: Double = 0.5.squareRoot()) -> Biquad {
        let w = 2 * Double.pi * fc / fs
        let al = sin(w) / (2 * q)
        let cw = cos(w)
        let a0 = 1 + al
        return Biquad((1 + cw) / 2 / a0, -(1 + cw) / a0, (1 + cw) / 2 / a0, (-2 * cw) / a0, (1 - al) / a0)
    }

    /// 二階 Butterworth 低通
    public static func lowpass(fs: Double, fc: Double, q: Double = 0.5.squareRoot()) -> Biquad {
        let w = 2 * Double.pi * fc / fs
        let al = sin(w) / (2 * q)
        let cw = cos(w)
        let a0 = 1 + al
        return Biquad((1 - cw) / 2 / a0, (1 - cw) / a0, (1 - cw) / 2 / a0, (-2 * cw) / a0, (1 - al) / a0)
    }
}

/// 功率比轉 dB
public func toDb(_ ratio: Double) -> Double { 10 * log10(max(ratio, 1e-30)) }
