// DSP 執行緒：所有解調、FFT 都在專用的序列佇列上跑，不佔用主執行緒（對應網頁版的 DSP Web Worker）。

import Accelerate
import Foundation
import HearKit

/// 約每 100 ms 回報一次的接收狀態
struct LevelInfo: Sendable {
    var score: Double
    /// 18 頻道功率（dB），掃描中為 nil
    var powersDb: [Double]?
    var offsetHz: Double
    var locked: ModemConfig?
    var stats: RxStats
}

/// 診斷頁的即時頻譜（16～22 kHz，dBFS）
struct SpectrumFrame: Sendable {
    var freqs: [Double]
    var db: [Double]
}

final class DSPEngine {
    private let queue = DispatchQueue(label: "hear.dsp", qos: .userInitiated)
    private var rx: AutoReceiver?
    private var fs: Double = 48000
    private var lastLevel = 0
    private var level = (score: 0.0, powers: [Double]?.none, offsetHz: 0.0)
    private var spectrumOn = false
    private var lastSpectrum = 0
    private var spectrumFFT: FFT?
    private let spectrumSize = 8192

    var onEvent: ((RxEvent) -> Void)?
    var onLevel: ((LevelInfo) -> Void)?
    var onLock: ((ModemConfig?) -> Void)?
    var onSpectrum: ((SpectrumFrame) -> Void)?

    /// 建立接收器（manual = nil 時自動偵測 8 組設定）
    func configure(fs: Double, manual: ModemConfig?, spectrum: Bool) {
        queue.async { [self] in
            self.fs = fs
            spectrumOn = spectrum
            spectrumFFT = spectrum ? FFT(spectrumSize) : nil
            lastLevel = 0
            lastSpectrum = 0
            rx = AutoReceiver(
                fs: fs,
                manual: manual,
                opts: .default,
                onEvent: { [weak self] e in self.map { s in s.post { s.onEvent?(e) } } },
                onHop: { [weak self] h in self?.level = (h.score, h.powers, h.offsetHz) },
                onLock: { [weak self] c in self.map { s in s.post { s.onLock?(c) } } },
                // 只有合法的協定 v3 封包（含緊急廣播的簽章片段）才算成功、才會鎖定頻段
                accept: { (try? decodePacket($0)) != nil })
        }
    }

    func reset() {
        queue.async { [self] in rx = nil }
    }

    /// 從音訊執行緒呼叫
    func push(_ samples: [Float]) {
        queue.async { [self] in
            guard let rx else { return }
            rx.push(samples)
            let total = rx.buffer.total
            if Double(total - lastLevel) >= fs / 10 {
                lastLevel = total
                let info = LevelInfo(
                    score: level.score,
                    powersDb: level.powers?.map { 10 * log10($0 + 1e-12) },
                    offsetHz: level.offsetHz,
                    locked: rx.locked,
                    stats: rx.stats)
                post { self.onLevel?(info) }
            }
            if spectrumOn, let fft = spectrumFFT, Double(total - lastSpectrum) >= fs / 12, total >= spectrumSize {
                lastSpectrum = total
                let frame = spectrum(rx.buffer, fft)
                post { self.onSpectrum?(frame) }
            }
        }
    }

    private func spectrum(_ buffer: SampleBuffer, _ fft: FFT) -> SpectrumFrame {
        let n = spectrumSize
        var x = buffer.latest(n)
        let w = hann(n)
        var sumW: Float = 0
        vDSP_sve(w, 1, &sumW, vDSP_Length(n))
        vDSP_vmul(x, 1, w, 1, &x, 1, vDSP_Length(n))
        var p = [Float](repeating: 0, count: n / 2 + 1)
        x.withUnsafeBufferPointer { xp in p.withUnsafeMutableBufferPointer { fft.powerSpectrum(xp, $0) } }
        // 振幅正規化成 dBFS：正弦波振幅 A → (A·ΣW/2)²
        let norm = Double(sumW / 2) * Double(sumW / 2)
        let hz = fs / Double(n)
        let lo = Int(16000 / hz)
        let hi = min(n / 2, Int(min(22000, fs / 2) / hz))
        var freqs: [Double] = []
        var db: [Double] = []
        // 每 4 個 bin 取最大值，減少點數
        var k = lo
        while k <= hi {
            var m: Float = 0
            for j in k..<min(k + 4, hi + 1) { m = max(m, p[j]) }
            freqs.append(Double(k) * hz)
            db.append(10 * log10(Double(m) / norm + 1e-14))
            k += 4
        }
        return SpectrumFrame(freqs: freqs, db: db)
    }

    private func post(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }
}
