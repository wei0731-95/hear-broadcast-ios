// 單次傳輸試驗（移植自網頁版 bench/trial.ts）：隨機 payload → 調變 → 通道 → 接收。

import Foundation
import HearKit

struct TrialSpec {
    var cfg: ModemConfig = DEFAULTS
    var ch: ChannelOptions
    var opts: RxOptions
    var rng: Rng
    var fsTx: Double = 48000
    var fsRx: Double = 44100
    var amp: Double = 0.6
    var len = 8
    var auto = false
    var repeats = 1
    var gapSec = 1.0
    var chunk = 2048
}

struct TrialResult {
    let ok: Bool
    let lockOk: Bool
    let wrong: Int
}

func randomPayload(_ rng: Rng, _ len: Int) -> [Int] { (0..<len).map { _ in Int((rng.next() * 256).rounded(.down)) } }

func runTrial(_ spec: TrialSpec) -> TrialResult {
    let payload = randomPayload(spec.rng, spec.len)
    let sig = synthesize(payload, spec.cfg, fs: spec.fsTx, amp: spec.amp)
    var y = channel(sig, fsTx: spec.fsTx, fsRx: spec.fsRx, spec.ch, spec.rng)
    if spec.repeats > 1 {
        for _ in 1..<spec.repeats {
            var ch = spec.ch
            ch.lead = spec.gapSec
            y += channel(sig, fsTx: spec.fsTx, fsRx: spec.fsRx, ch, spec.rng)
        }
    }
    let expected = payload.map { UInt8($0) }
    var got = false
    var wrong = 0
    var lock: ModemConfig?
    let onEvent: (RxEvent) -> Void = { e in
        guard case .message(let m) = e else { return }
        if m.payload == expected { got = true } else { wrong += 1 }
    }
    if !spec.auto {
        let r = Receiver(fs: spec.fsRx, cfg: spec.cfg, opts: spec.opts, onEvent: onEvent)
        y.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                r.push(UnsafeBufferPointer(rebasing: p[i..<min(p.count, i + spec.chunk)]))
                i += spec.chunk
            }
        }
    } else {
        let a = AutoReceiver(fs: spec.fsRx, opts: spec.opts, onEvent: onEvent, onLock: { c in if let c { lock = c } })
        y.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                a.push(UnsafeBufferPointer(rebasing: p[i..<min(p.count, i + spec.chunk)]))
                i += spec.chunk
            }
        }
    }
    let lockOk = lock.map { $0.f0 == spec.cfg.f0 && $0.ts == spec.cfg.ts } ?? false
    return TrialResult(ok: got, lockOk: lockOk, wrong: wrong)
}

struct TrialStats {
    var ok = 0
    var lock = 0
    var wrong = 0
    var n = 0
    var rate: Double { Double(ok) / Double(n) }
    var lockRate: Double { Double(lock) / Double(n) }
}

/// 執行 n 次試驗；試驗之間互不相依，平行執行以縮短時間（每次試驗有自己的 PRNG，結果仍可重現）
func runTrials(_ n: Int, _ mk: @escaping (Int) -> TrialSpec) -> TrialStats {
    var results = [TrialResult?](repeating: nil, count: n)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: n) { i in
        let r = runTrial(mk(i))
        lock.lock()
        results[i] = r
        lock.unlock()
    }
    var s = TrialStats(n: n)
    for r in results.compactMap({ $0 }) {
        if r.ok { s.ok += 1 }
        if r.lockOk { s.lock += 1 }
        s.wrong += r.wrong
    }
    return s
}

/// 自動偵測輪流使用的 8 組設定
func candidateAt(_ i: Int) -> ModemConfig { CANDIDATES[i % CANDIDATES.count] }
