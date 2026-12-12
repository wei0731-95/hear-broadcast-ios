// 連續相位 FSK 調變（對應網頁版 src/modem/fsk.ts）。
// App 本身只接收；調變器用於測試（來回驗證）與診斷頁。
//
// 封包格式（符號序列）：前導碼 A B A B ｜ len ｜ (~len)&0xFF ｜ RS(payload, nsym)
// 每個位元組拆成高 4 bits、低 4 bits 兩個符號，資料音 index = 2 + nibble。

import Foundation

/// 18 個頻道的頻率（Hz）
public func channelFreqs(_ c: ModemConfig) -> [Double] { (0..<NT).map { c.f0 + Double($0) * c.df } }

/// 符號長度（樣本數）
public func symbolSamples(_ c: ModemConfig, _ fs: Double) -> Int { Int((c.ts * fs).rounded()) }

/// 把 payload 組成符號序列
public func frameSymbols(_ payload: [Int], _ c: ModemConfig) -> [Int] {
    precondition(payload.count >= 1 && payload.count <= c.maxLen, "payload 長度必須是 1～\(c.maxLen)")
    let bytes = [payload.count, ~payload.count & 0xff] + rsEncode(payload, nsym: c.nsym)
    var sym = PREAMBLE
    for b in bytes {
        sym.append(DATA_BASE + (b >> 4))
        sym.append(DATA_BASE + (b & 15))
    }
    return sym
}

/// payload 長度對應的符號總數
public func packetSymbols(_ len: Int, _ c: ModemConfig) -> Int { PREAMBLE.count + 2 * (2 + len + c.nsym) }

/// 封包播放秒數（含前後延長音與靜音）
public func packetDuration(_ len: Int, _ c: ModemConfig) -> Double {
    Double(packetSymbols(len, c)) * c.ts + 2 * (Synth.edge + Synth.pad)
}

/// 產生柔和版音訊（連續相位、升餘弦滑音、前後延長音淡入淡出）
public func synthesize(_ payload: [Int], _ c: ModemConfig, fs: Double, amp: Double = Synth.defaultAmp) -> [Float] {
    synthesizeSymbols(frameSymbols(payload, c), c, fs: fs, amp: amp)
}

public func synthesizeSymbols(_ sym: [Int], _ c: ModemConfig, fs: Double, amp: Double) -> [Float] {
    let F = channelFreqs(c)
    let N = symbolSamples(c, fs)
    let E = Int((Synth.edge * fs).rounded())
    let G = max(1, Int((Synth.glide * Double(N)).rounded()))
    let pad = Int((Synth.pad * fs).rounded())
    let total = pad * 2 + E * 2 + N * sym.count
    var out = [Float](repeating: 0, count: total)
    var ph = 0.0
    var k = pad
    var prev = F[sym[0]]
    func tone(_ f: Double, _ n: Int, _ env: (Int) -> Double) {
        let w = 2 * Double.pi * f / fs
        for i in 0..<n {
            out[k] = Float(sin(ph) * env(i) * amp)
            k += 1
            ph += w
        }
    }
    tone(prev, E) { i in 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(E)) }
    for s in sym {
        let f1 = F[s]
        for i in 0..<N {
            let f = i < G ? prev + (f1 - prev) * (0.5 - 0.5 * cos(Double.pi * Double(i) / Double(G))) : f1
            out[k] = Float(sin(ph) * amp)
            k += 1
            ph += 2 * Double.pi * f / fs
        }
        ph = fmod(ph, 2 * Double.pi)
        prev = f1
    }
    tone(prev, E) { i in 0.5 + 0.5 * cos(Double.pi * Double(i) / Double(E)) }
    return out
}

/// 線性掃頻（相位連續），前後 50 ms 淡入淡出
public func sweep(fs: Double, f1: Double, f2: Double, sec: Double, amp: Double) -> [Float] {
    let n = Int((fs * sec).rounded())
    var y = [Float](repeating: 0, count: n)
    let fade = (0.05 * fs).rounded()
    var ph = 0.0
    for i in 0..<n {
        let f = f1 + (f2 - f1) * Double(i) / Double(n)
        let env = min(1, Double(i) / fade, Double(n - 1 - i) / fade)
        y[i] = Float(amp * sin(ph) * (0.5 - 0.5 * cos(Double.pi * max(0, env))))
        ph += 2 * Double.pi * f / fs
    }
    return y
}
