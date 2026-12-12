// 通道模擬（移植自網頁版 bench/channel.ts）：回音、白噪音、300 Hz 低頻干擾、高頻衰減、
// 都卜勒（含時變速度）、多路徑移動衰落、窄頻干擾。PRNG 與網頁版相同（mulberry32），種子相同時情境一致。

import Foundation
import HearKit

/// mulberry32：與網頁版相同的 32-bit PRNG
final class Rng {
    private var a: UInt32
    init(_ seed: Int) { a = UInt32(truncatingIfNeeded: seed) }

    func next() -> Double {
        a = a &+ 0x6d2b_79f5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

/// 標準常態分布（Box-Muller）
func gauss(_ rng: Rng) -> Double {
    var u = 0.0
    while u == 0 { u = rng.next() }
    let v = rng.next()
    return (-2 * log(u)).squareRoot() * cos(2 * Double.pi * v)
}

enum Velocity {
    case constant(Double)
    case varying((Double) -> Double)

    func at(_ t: Double) -> Double {
        switch self {
        case .constant(let v): v
        case .varying(let f): f(t)
        }
    }

    var isZero: Bool { if case .constant(let v) = self { return v == 0 } else { return false } }
}

struct ChannelOptions {
    var gain: Double
    var noise: Double
    var rev: Double
    var rt: Double
    var hfLoss = false
    var velocity: Velocity = .constant(0)
    var tones: [(Double, Double)] = []
    var lead: Double?
    var lowHum = true
    var multipathMotion = false
}

private func warp(_ x: [Float], _ n: Int, _ pos: (Int) -> Double) -> [Float] {
    var o = [Float](repeating: 0, count: max(0, n))
    for i in 0..<max(0, n) {
        let s = pos(i)
        let a = Int(s.rounded(.down))
        let f = s - Double(a)
        let xa = a >= 0 && a < x.count ? Double(x[a]) : 0
        let xb = a + 1 >= 0 && a + 1 < x.count ? Double(x[a + 1]) : 0
        o[i] = Float(xa * (1 - f) + xb * f)
    }
    return o
}

/// 依取樣率與都卜勒伸縮重新取樣：r(t) = s(τ(t))，τ(t) = ∫ α(u) du
func resampleDoppler(_ x: [Float], fsTx: Double, fsRx: Double, velocity: Velocity) -> [Float] {
    let r = fsRx / fsTx
    switch velocity {
    case .constant(let v):
        let alpha = 1 + v / DOPPLER.soundSpeed
        if r == 1 && alpha == 1 { return x }
        let n = Int((Double(x.count) * r / alpha).rounded(.down))
        return warp(x, n) { Double($0) / r * alpha }
    case .varying(let f):
        let n = Int((Double(x.count) * r / (1 + 2 / DOPPLER.soundSpeed)).rounded(.down))
        var taus = [Double](repeating: 0, count: n)
        var tau = 0.0
        for i in 0..<n {
            taus[i] = tau
            tau += (1 + f(Double(i) / fsRx) / DOPPLER.soundSpeed) / r
        }
        var m = n
        while m > 0 && taus[m - 1] >= Double(x.count - 1) { m -= 1 }
        return warp(x, m) { taus[$0] }
    }
}

private func displacement(_ v: Velocity, _ n: Int, _ fs: Double) -> [Double] {
    var p = [Double](repeating: 0, count: n)
    var acc = 0.0
    for i in 0..<n {
        p[i] = acc
        acc += v.at(Double(i) / fs) / fs
    }
    return p
}

/// 模擬喇叭 → 空氣 → 手機麥克風
func channel(_ sig: [Float], fsTx: Double, fsRx: Double, _ o: ChannelOptions, _ rng: Rng) -> [Float] {
    var s = sig
    if o.hfLoss {
        let f1 = Biquad.lowpass(fs: fsTx, fc: 19000)
        let f2 = Biquad.lowpass(fs: fsTx, fc: 19000)
        s = s.map { Float(f2.process(f1.process(Double($0)))) }
    }
    let x = resampleDoppler(s, fsTx: fsTx, fsRx: fsRx, velocity: o.velocity)
    let disp = o.multipathMotion && !o.velocity.isZero ? displacement(o.velocity, x.count, fsRx) : nil
    let lead = jsRound(fsRx * (o.lead ?? (0.3 + rng.next())))
    let tail = jsRound(fsRx * 0.5)
    var y = [Double](repeating: 0, count: lead + x.count + tail + jsRound(fsRx * o.rt))
    var taps: [(Int, Double)] = [(0, 1)]
    for _ in 0..<300 {
        let d = rng.next() * o.rt
        let delay = jsRound((0.003 + d) * fsRx)
        taps.append((delay, o.rev * gauss(rng) * exp(-6.9 * d / o.rt) / 30.0.squareRoot()))
    }
    for k in 0..<taps.count {
        let (d, g) = taps[k]
        if g == 0 { continue }
        let gg = g * o.gain
        let off = lead + d
        guard let disp, k != 0 else {
            for i in 0..<x.count { y[off + i] += Double(x[i]) * gg }
            continue
        }
        let scale = (1 - cos(rng.next() * Double.pi)) * fsRx / DOPPLER.soundSpeed
        for i in 0..<x.count {
            let pos = Double(i) - disp[i] * scale
            let a = Int(pos.rounded(.down))
            if a < 0 || a + 1 >= x.count { continue }
            let f = pos - Double(a)
            y[off + i] += (Double(x[a]) * (1 - f) + Double(x[a + 1]) * f) * gg
        }
    }
    for i in 0..<y.count {
        y[i] += o.noise * gauss(rng)
        if o.lowHum {
            y[i] += 0.3 * sin(2 * Double.pi * 300 * Double(i) / fsRx) * sin(2 * Double.pi * 1.3 * Double(i) / fsRx)
        }
    }
    for (f, a) in o.tones {
        let ph = rng.next() * 2 * Double.pi
        for i in 0..<y.count { y[i] += a * sin(2 * Double.pi * f * Double(i) / fsRx + ph) }
    }
    return y.map { Float($0) }
}

/// 標準情境（網頁版 README 第 5 節）
enum Scenario {
    static let quiet = ChannelOptions(gain: 0.05, noise: 0.002, rev: 0, rt: 0.05)
    static let medium = ChannelOptions(gain: 0.05, noise: 0.02, rev: 0.5, rt: 0.4)
    static let strong = ChannelOptions(gain: 0.05, noise: 0.05, rev: 0.7, rt: 0.8)
    static let extreme = ChannelOptions(gain: 0.05, noise: 0.1, rev: 1.0, rt: 1.2)
    static let hfQuiet = ChannelOptions(gain: 0.05, noise: 0.002, rev: 0, rt: 0.05, hfLoss: true)
    static let hfMedium = ChannelOptions(gain: 0.05, noise: 0.02, rev: 0.5, rt: 0.4, hfLoss: true)
}

/// 手持微動
func handJitter(_ rng: Rng) -> Velocity {
    let a1 = 0.05 + 0.1 * rng.next()
    let a2 = 0.03 + 0.05 * rng.next()
    let p1 = 0.8 + 1.2 * rng.next()
    let p2 = 0.3 + 0.4 * rng.next()
    let ph1 = rng.next() * 2 * Double.pi
    let ph2 = rng.next() * 2 * Double.pi
    return .varying { t in a1 * sin(2 * Double.pi * t / p1 + ph1) + a2 * sin(2 * Double.pi * t / p2 + ph2) }
}

/// 走路：速度在 0.5～1.5 m/s 之間緩慢變化（週期約 3～5 秒），方向隨機
func walkingVelocity(_ rng: Rng) -> Velocity {
    let sign: Double = rng.next() < 0.5 ? -1 : 1
    let period = 3 + 2 * rng.next()
    let ph = rng.next() * 2 * Double.pi
    return .varying { t in sign * (1 + 0.5 * sin(2 * Double.pi * t / period + ph)) }
}
