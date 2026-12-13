// 自動偵測頻段（對應網頁版 src/modem/autoReceiver.ts）。
//
//   1. 掃描：8 組候選設定（4 個頻段 × 標準／穩定）共用一個 16 秒環形緩衝區，每組只算 6 個頻道。
//   2. 鎖定：第一則成功解碼（且通過協定檢查）後只保留該組，切回完整模式（18 頻道）。
//   3. 重新掃描：鎖定後 60 秒沒有成功解碼、且接收器處於搜尋狀態時，回到 8 組掃描。
// 輸入先經過兩級 Butterworth 高通（14.5 kHz），去掉人聲與列車噪音。

import Foundation

public final class AutoReceiver {
    public let fs: Double
    public let buffer: SampleBuffer
    public let spectra: SpectrumCache
    public private(set) var stats = RxStats()
    public let opts: RxOptions
    /// 目前鎖定的設定（nil = 掃描中）
    public private(set) var locked: ModemConfig?
    public private(set) var receivers: [Receiver] = []

    private let cands: [ModemConfig]
    private let manual: ModemConfig?
    private let relock: Double
    private let hp1: Biquad
    private let hp2: Biquad
    private let onEvent: (RxEvent) -> Void
    private let onHop: (HopInfo) -> Void
    private let onLock: (ModemConfig?) -> Void
    private let accept: (([UInt8]) -> Bool)?
    private var pending = -1
    private var lastOk = 0
    private var scores: [Double] = []

    public init(
        fs: Double,
        candidates: [ModemConfig] = CANDIDATES,
        manual: ModemConfig? = nil,
        opts: RxOptions = .baseline,
        relockSec: Double = AUTO.relockSec,
        onEvent: @escaping (RxEvent) -> Void = { _ in },
        onHop: @escaping (HopInfo) -> Void = { _ in },
        onLock: @escaping (ModemConfig?) -> Void = { _ in },
        accept: (([UInt8]) -> Bool)? = nil
    ) {
        self.fs = fs
        cands = candidates
        self.manual = manual
        self.opts = opts
        relock = relockSec * fs
        self.onEvent = onEvent
        self.onHop = onHop
        self.onLock = onLock
        self.accept = accept
        buffer = SampleBuffer(fs: fs)
        spectra = SpectrumCache(buffer: buffer, fs: fs)
        hp1 = Biquad.highpass(fs: fs, fc: AUTO.highpassHz)
        hp2 = Biquad.highpass(fs: fs, fc: AUTO.highpassHz)
        if let manual {
            receivers = [make(manual, 0, false)]
            locked = manual
        } else {
            scanAll()
        }
    }

    /// 是否在掃描
    public var scanning: Bool { locked == nil }

    private func make(_ c: ModemConfig, _ i: Int, _ scan: Bool) -> Receiver {
        Receiver(
            fs: fs, cfg: c, opts: opts, buffer: buffer, spectra: spectra, scan: scan,
            onEvent: { [unowned self] e in self.handle(i, e) },
            onHop: { [unowned self] h in self.level(i, h) })
    }

    /// 回到 8 組掃描
    public func scanAll() {
        if manual != nil { return }
        locked = nil
        pending = -1
        receivers = cands.enumerated().map { make($0.element, $0.offset, true) }
        scores = cands.map { _ in 0 }
        onLock(nil)
    }

    private func handle(_ i: Int, _ ev: RxEvent) {
        var e = ev
        if case .message(let m) = ev, let accept, !accept(m.payload) {
            e = .failure(RxFailure(error: "payload 格式不符", stage: .body, cfg: m.cfg, start: m.start))
        }
        switch e {
        case .message(let m):
            stats.ok += 1
            if m.combined { stats.combined += 1 }
            lastOk = buffer.total
            if locked == nil && pending < 0 { pending = i }
        case .failure:
            stats.fail += 1
        }
        onEvent(e)
    }

    private func level(_ i: Int, _ h: HopInfo) {
        if locked != nil {
            onHop(h)
            return
        }
        scores[i] = h.score
        if i == 0 {
            onHop(HopInfo(t: h.t, score: scores.max() ?? 0, powers: nil, offsetHz: h.offsetHz))
        }
    }

    /// 推入麥克風樣本
    public func push(_ chunk: UnsafeBufferPointer<Float>) {
        let h1 = hp1
        let h2 = hp2
        buffer.write(chunk) { h2.process(h1.process($0)) }
        for r in receivers { r.run() }
        if pending >= 0 {
            let i = pending
            pending = -1
            // 掃描中 receivers 與 cands 一一對應（scanAll 依序建立），直接用索引（與網頁版相同）
            let r = receivers[i]
            r.setFullMode()
            receivers = [r]
            locked = cands[i]
            onLock(locked)
        } else if manual == nil, locked != nil,
                  Double(buffer.total - lastOk) > relock,
                  receivers[0].state == .search {
            scanAll()
        }
    }

    public func push(_ chunk: [Float]) { chunk.withUnsafeBufferPointer { push($0) } }
}
