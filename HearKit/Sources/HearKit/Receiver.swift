// 接收端（串流處理），逐行移植自網頁版 src/modem/receiver.ts。
//
// 流程：
//   1. 偵測：每個 hop（N/12）對結尾在 t、長度 0.75N 的視窗算同步音 A、B 的分數，
//      偵測分數 = min(rb(t), ra(t−k), rb(t−2k), ra(t−3k))，超過 0.3 觸發。
//   2. 找峰值：觸發後再追蹤 N 個樣本，取分數最高點，粗估封包起點。
//   3. 精細對齊：在 ±N/4 內以 1 ms 步長搜尋；開啟都卜勒補償時同時估計頻偏（α）。
//   4. 解 header（len 與 ~len），不合法就放棄，從 p + 4N 之後重新搜尋。
//   5. 收完整個封包後判定每個資料符號，RS 解碼；失敗時依序嘗試抹除解碼、重送合併。

import Foundation

/// 成功解碼的訊息
public struct RxMessage: Sendable {
    public let payload: [UInt8]
    /// RS 自動修正的位元組數
    public let fixed: Int
    /// 使用的抹除數
    public let erasures: Int
    /// 訊號品質：解碼符號的目標音功率占 18 頻道總功率的平均值（0～1）
    public let quality: Double
    /// 是否靠重送合併才解出
    public let combined: Bool
    /// 估計的頻偏（Hz）
    public let offsetHz: Double
    /// 偵測分數
    public let score: Double
    public let cfg: ModemConfig
    /// 封包起點、終點（絕對樣本索引）
    public let start: Int
    public let end: Int
}

/// 解碼失敗
public struct RxFailure: Sendable {
    public enum Stage: String, Sendable { case header, body }
    public let error: String
    public let stage: Stage
    public let cfg: ModemConfig
    public let start: Int
}

public enum RxEvent: Sendable {
    case message(RxMessage)
    case failure(RxFailure)

    public var isOK: Bool { if case .message = self { return true } else { return false } }
}

/// 每個 hop 的狀態（給 UI 顯示用）
public struct HopInfo: Sendable {
    public let t: Int
    public let score: Double
    /// 18 頻道功率（掃描模式時為 nil）
    public let powers: [Double]?
    /// 目前最佳頻偏（Hz）
    public let offsetHz: Double
}

public struct RxStats: Sendable {
    public var ok = 0
    public var fail = 0
    public var combined = 0
    public init() {}
}

public enum RxState: Sendable { case search, peak, header, body }

/// 解調中封包的狀態（以參考比較身分）
final class Demod {
    var p: Int
    var alpha: Double
    var pos: Double
    var syms: [[Double]] = []
    var dec: [SymbolDecision?] = []
    var quality = 0.0
    var score: Double
    var target = 0

    init(p: Int, alpha: Double, score: Double) {
        self.p = p
        self.alpha = alpha
        self.pos = Double(p)
        self.score = score
    }
}

/// 重送合併工作
private struct CombineJob {
    let cur: Demod
    let other: Demod
    let len: Int
    let reserve: Int
}

/// 低 SNR 偵測：把「同步音 / 噪音」倍數 z 映射到 0～1，使 z = snrThreshold 時恰為 RX.threshold
private let SNR_MAP = RX.snrThreshold * (1 - RX.threshold) / RX.threshold

public final class Receiver {
    public let fs: Double
    public let cfg: ModemConfig
    public let opts: RxOptions
    public let N: Int
    public let hop: Int
    public let k: Int
    public let Wd: Int
    public let F: [Double]
    /// 同步音的參考頻率（頻偏換算 α 用）
    public let fRef: Double
    public let buffer: SampleBuffer
    public private(set) var stats = RxStats()
    public private(set) var scan: Bool
    public private(set) var state: RxState = .search
    var nextHop: Int
    var quietUntil = 0
    public var onEvent: (RxEvent) -> Void
    public var onHop: ((HopInfo) -> Void)?
    /// 最近一次的偵測分數
    public private(set) var lastScore = 0.0

    private let ownsBuffer: Bool
    private let spectra: SpectrumCache?
    private let detector: SymbolDetector
    private let coefAll: [Double]
    private var win: [Float]
    private var symWin: [Float]
    private let symLen: Int
    private let symOff: Int
    private let segments: Int
    private let maxSymbols: Int
    private var histA: [[Double]] = []
    private var histB: [[Double]] = []
    private var histZA: [[Double]] = []
    private var histZB: [[Double]] = []
    private var trigScore = 0.0
    private var best: (s: Double, t: Int, o: Int) = (0, 0, 0)
    private var peakUntil = 0
    private var demod: Demod?
    private var len = 0
    private var lenSoft = false
    private var S = 0
    private let store: CombiningStore
    private var background: [Demod] = []
    private var jobs: [CombineJob] = []
    private var table: OffsetTable?
    private var lastOffsetIdx = 0
    private var lastHeaderSoft = false

    public init(
        fs: Double,
        cfg: ModemConfig = DEFAULTS,
        opts: RxOptions = .baseline,
        buffer: SampleBuffer? = nil,
        spectra: SpectrumCache? = nil,
        scan: Bool = false,
        detector: SymbolDetector = defaultDetector,
        onEvent: @escaping (RxEvent) -> Void = { _ in },
        onHop: ((HopInfo) -> Void)? = nil
    ) {
        self.fs = fs
        self.cfg = cfg
        self.opts = opts
        self.scan = scan
        self.detector = detector
        self.onEvent = onEvent
        self.onHop = onHop
        F = channelFreqs(cfg)
        fRef = cfg.f0 + cfg.df / 2
        N = symbolSamples(cfg, fs)
        hop = max(1, jsRound(Double(N) / RX.hopDiv))
        k = jsRound(Double(N) / Double(hop))
        Wd = jsRound(Double(N) * RX.detectWin)
        symLen = jsRound((opts.accumulation ? RX.symWinLenAccum : RX.symWinLen) * Double(N))
        symOff = jsRound(RX.symWinStart * Double(N))
        segments = opts.accumulation ? RX.accumSegments : 1
        maxSymbols = HEADER_SYMBOLS + 2 * (cfg.maxLen + cfg.nsym)
        ownsBuffer = buffer == nil
        let buf = buffer ?? SampleBuffer(fs: fs)
        self.buffer = buf
        coefAll = F.map { goertzelCoef($0, fs) }
        win = [Float](repeating: 0, count: Wd)
        symWin = [Float](repeating: 0, count: symLen)
        nextHop = buf.total + Wd
        store = CombiningStore(fs: fs)
        if opts.doppler || opts.snrDetect {
            let sp = spectra ?? SpectrumCache(buffer: buf, fs: fs)
            self.spectra = sp
            let binHz = sp.binHz(Wd)
            let maxShift = opts.doppler ? DOPPLER.maxShiftHz : 0
            let tb = buildOffsetTable(F, binHz: binHz, maxShiftHz: maxShift, fRef: fRef)
            table = tb
            lastOffsetIdx = (tb.offsets.count - 1) / 2
        } else {
            self.spectra = nil
        }
    }

    /// 推入新的音訊樣本（自己擁有緩衝區時使用）
    public func push(_ chunk: UnsafeBufferPointer<Float>) {
        precondition(ownsBuffer, "共用緩衝區的接收器請由 AutoReceiver 推入")
        buffer.write(chunk)
        run()
    }

    public func push(_ chunk: [Float]) { chunk.withUnsafeBufferPointer { push($0) } }

    /// 處理緩衝區中所有新的 hop，並推進解碼狀態機
    public func run() {
        let total = buffer.total
        while total >= nextHop {
            onHopAt(nextHop)
            nextHop += hop
        }
        advance()
    }

    /// 切換成完整模式（自動偵測鎖定後）
    public func setFullMode() {
        scan = false
        clearHist()
    }

    private func clearHist() {
        histA = []
        histB = []
        histZA = []
        histZB = []
    }

    // MARK: - 偵測

    private func onHopAt(_ t: Int) {
        let a: [Double]
        let b: [Double]
        var za: [Double]?
        var zb: [Double]?
        var powers: [Double]?
        if table == nil {
            buffer.windowed(t - Wd, Wd, into: &win)
            let idx = scan ? AUTO.scanChannels : Array(0..<NT)
            var P = [Double](repeating: 0, count: idx.count)
            var sum = 1e-12
            win.withUnsafeBufferPointer { x in
                for j in 0..<idx.count {
                    P[j] = goertzel(x, coefAll[idx[j]])
                    sum += P[j]
                }
            }
            a = [P[0] / sum]
            b = [P[1] / sum]
            if !scan { powers = P }
        } else {
            let r = fftHop(t)
            a = r.a
            b = r.b
            za = r.za
            zb = r.zb
            powers = r.powers
        }
        histA.append(a)
        histB.append(b)
        if let za, let zb {
            histZA.append(za)
            histZB.append(zb)
        }
        if histA.count > 6 * k {
            histA.removeFirst()
            histB.removeFirst()
            if !histZA.isEmpty {
                histZA.removeFirst()
                histZB.removeFirst()
            }
        }
        let ratio = patternScore(histA, histB)
        let trig = za != nil ? patternScore(histZA, histZB) : ratio
        lastScore = trig.score
        onHop?(HopInfo(t: t, score: trig.score, powers: powers, offsetHz: offsetHzOf(trig.o)))
        if t < quietUntil { return }
        let fire = za != nil
            ? trig.score > RX.threshold && ratio.score > RX.snrRatioFloor
            : trig.score > RX.threshold
        if state == .search && fire {
            state = .peak
            best = (ratio.score, t, za != nil ? trig.o : ratio.o)
            trigScore = trig.score
            peakUntil = t + N
        } else if state == .peak {
            if ratio.score > best.s {
                best = (ratio.score, t, ratio.o)
                if za != nil { peakUntil = max(peakUntil, t + (N >> 1)) }
            }
            trigScore = max(trigScore, trig.score)
            if t >= peakUntil {
                state = .header
                let p = jsRound(Double(best.t) + Double(N - Wd) / 2 - 4 * Double(N))
                let alpha = offsetToAlpha(offsetHzOf(best.o), fRef)
                demod = Demod(p: p, alpha: alpha, score: trigScore)
            }
        }
    }

    /// 前導碼樣式分數：所有頻偏中 min(b(t), a(t−k), b(t−2k), a(t−3k)) 的最大值
    private func patternScore(_ A: [[Double]], _ B: [[Double]]) -> (score: Double, o: Int) {
        let n = A.count
        var score = 0.0
        var bestO = 0
        if n > 3 * k {
            let b0 = B[n - 1]
            let a1 = A[n - 1 - k]
            let b2 = B[n - 1 - 2 * k]
            let a3 = A[n - 1 - 3 * k]
            for o in 0..<b0.count {
                let m = min(b0[o], a1[o], b2[o], a3[o])
                if m > score {
                    score = m
                    bestO = o
                }
            }
        }
        return (score, bestO)
    }

    /// FFT 前端的一個 hop：對每個候選頻偏算同步音 A、B 的分數
    private func fftHop(_ t: Int) -> (a: [Double], b: [Double], za: [Double]?, zb: [Double]?, powers: [Double]?) {
        let tb = table!
        let spec = spectra!.get(t, Wd)
        let nOff = tb.offsets.count
        let lim = spec.count - 1
        var a = [Double](repeating: 0, count: nOff)
        var b = [Double](repeating: 0, count: nOff)
        let snr = opts.snrDetect
        var za = snr ? [Double](repeating: 0, count: nOff) : nil
        var zb = snr ? [Double](repeating: 0, count: nOff) : nil
        var powers: [Double]?
        tb.bins.withUnsafeBufferPointer { bins in
            spec.withUnsafeBufferPointer { sp in
                @inline(__always) func at(_ i: Int) -> Double { Double(sp[min(bins[i], lim)]) }
                var peak = 0.0
                if snr {
                    let lo = max(0, bins[0] - 2)
                    let hi = min(lim, bins[(nOff - 1) * NT + NT - 1] + 2)
                    if lo <= hi { for i in lo...hi where Double(sp[i]) > peak { peak = Double(sp[i]) } }
                }
                for o in 0..<nOff {
                    let base = o * NT
                    let pa = at(base)
                    let pb = at(base + 1)
                    var sum = 0.0
                    var m1 = 0.0
                    var m2 = 0.0
                    for j in 0..<NT {
                        let v = at(base + j)
                        sum += v
                        if v > m1 {
                            m2 = m1
                            m1 = v
                        } else if v > m2 { m2 = v }
                    }
                    if scan && !snr {
                        var s6 = 1e-12
                        for j in AUTO.scanChannels { s6 += at(base + j) }
                        a[o] = pa / s6
                        b[o] = pb / s6
                    } else {
                        a[o] = pa / (sum + 1e-12)
                        b[o] = pb / (sum + 1e-12)
                    }
                    if snr {
                        let noise = (sum - m1 - m2) / Double(NT - 2) + 1e-20
                        let x = pa / (noise + RX.snrDominance * max(0, peak - pa))
                        let y = pb / (noise + RX.snrDominance * max(0, peak - pb))
                        za![o] = x / (x + SNR_MAP)
                        zb![o] = y / (y + SNR_MAP)
                    }
                }
                if !scan {
                    var P = [Double](repeating: 0, count: NT)
                    let base = lastOffsetIdx * NT
                    for j in 0..<NT { P[j] = at(base + j) }
                    powers = P
                }
            }
        }
        return (a, b, za, zb, powers)
    }

    private func offsetHzOf(_ o: Int) -> Double {
        guard let table, o < table.offsets.count else { return 0 }
        return table.offsets[o]
    }

    // MARK: - 解調

    /// 計算從 start 開始一個解碼窗內，在伸縮比例 alpha 下 18 個頻道的功率
    private func symbolPowersAt(_ start: Int, _ alpha: Double) -> [Double] {
        var P = [Double](repeating: 0, count: NT)
        buffer.windowed(start, symLen, into: &symWin)
        for i in 0..<NT { P[i] = windowPower(F[i] * alpha) }
        return P
    }

    /// 最近一次 symbolPowersAt 的視窗中，頻率 f 的功率
    private func windowPower(_ f: Double) -> Double {
        symWin.withUnsafeBufferPointer { segmentedPower($0, 2 * Double.pi * f / fs, segments, RX.accumMetric) }
    }

    /// 符號 j 在起點 p、伸縮比例 alpha 下的解碼窗起點
    private func symStart(_ p: Int, _ j: Int, _ alpha: Double) -> Int {
        if alpha == 1 { return p + j * N + symOff }
        return jsRound(Double(p) + Double(j * N + symOff) / alpha)
    }

    /// 前導碼對齊分數：4 個前導碼符號「目標音占 18 頻道總功率比例」之和
    private func preambleMetric(_ p: Int, _ alpha: Double) -> Double {
        var s = 0.0
        for j in 0..<PREAMBLE.count {
            let P = symbolPowersAt(symStart(p, j, alpha), alpha)
            var sum = 1e-12
            for v in P { sum += v }
            s += P[PREAMBLE[j]] / sum
        }
        return s
    }

    /// 在 ±range 內以 1 ms 步長搜尋最佳起點
    private func alignTime(_ p0: Int, _ alpha: Double, _ range: Int) -> (Int, Double) {
        let step = max(1, jsRound(fs * RX.alignStep))
        var bestP = p0
        var bs = -1.0
        var d = -range
        while d <= range {
            let s = preambleMetric(p0 + d, alpha)
            if s > bs {
                bs = s
                bestP = p0 + d
            }
            d += step
        }
        return (bestP, bs)
    }

    /// 在前導碼上精細估計頻偏
    private func alignFreq(_ p: Int, _ alpha0: Double) -> Double {
        let off0 = (alpha0 - 1) * fRef
        var bestA = alpha0
        var bs = -1.0
        var d = -DOPPLER.fineRangeHz
        while d <= DOPPLER.fineRangeHz {
            let alpha = offsetToAlpha(off0 + d, fRef)
            let s = preambleMetric(p, alpha)
            if s > bs {
                bs = s
                bestA = alpha
            }
            d += DOPPLER.fineStepHz
        }
        return bestA
    }

    /// 精細對齊：決定封包起點 p 與初始 α
    private func align(_ d: Demod) {
        let R = jsRound(Double(N) * RX.alignRange)
        if !opts.doppler {
            (d.p, d.quality) = alignTime(d.p, 1, R)
            d.alpha = 1
        } else {
            d.p = alignTime(d.p, d.alpha, R).0
            d.alpha = alignFreq(d.p, d.alpha)
            (d.p, d.quality) = alignTime(d.p, d.alpha, jsRound(Double(R) / 3))
        }
        d.pos = Double(d.p)
    }

    /// 下一個符號的解碼窗是否已經收齊
    private func ready(_ d: Demod) -> Bool {
        let a = opts.doppler ? d.alpha : 1
        return d.pos + Double(symOff + symLen) / a + 2 <= Double(buffer.total)
    }

    /// 解調下一個符號；known = 已知頻道（前導碼），資料符號傳 -1
    private func demodNext(_ d: Demod, _ known: Int) {
        let doppler = opts.doppler
        let start = doppler ? jsRound(d.pos + Double(symOff) / d.alpha) : Int(d.pos) + symOff
        let P = symbolPowersAt(start, doppler ? d.alpha : 1)
        var dec: SymbolDecision?
        var ch = known
        var conf = Double.infinity
        if known < 0 {
            let r = detector.decide(P[DATA_BASE...])
            dec = r
            ch = DATA_BASE + r.value
            conf = r.confidence
        }
        d.syms.append(P)
        d.dec.append(dec)
        if doppler && opts.tracking && conf >= DOPPLER.trackMinConfidence {
            // 決策導向追蹤：在判定的頻道兩側各探測一次，以拋物線內插估計實際頻率
            let fc = F[ch] * d.alpha
            let h = DOPPLER.trackProbeHz
            let pm = windowPower(fc - h)
            let pp = windowPower(fc + h)
            let delta = parabolicPeak(pm, P[ch], pp) * h
            let measured = (fc + delta) / F[ch]
            d.alpha += DOPPLER.trackGain * (measured - d.alpha)
            let lim = DOPPLER.maxShiftHz / fRef
            d.alpha = min(1 + lim, max(1 - lim, d.alpha))
        }
        d.pos += doppler ? Double(N) / d.alpha : Double(N)
    }

    /// 封包最後一個符號解碼窗結束的估計位置（含都卜勒伸縮的最壞情況）
    private func endOf(_ d: Demod, _ symbols: Int) -> Double {
        let stretch = opts.doppler ? 1 + DOPPLER.maxShiftHz / fRef : 1
        return Double(d.p) + Double(symbols * N) * stretch
    }

    private func advance() {
        let margin = Double(jsRound(Double(N) * RX.margin))
        let total = Double(buffer.total)
        runBackground()
        if state == .header, let d = demod, total >= endOf(d, HEADER_SYMBOLS) + margin {
            align(d)
            for j in 0..<HEADER_SYMBOLS { demodNext(d, j < PREAMBLE.count ? PREAMBLE[j] : -1) }
            let l = decodeHeader(d.dec, d.syms)
            if l == 0 {
                headerFailed(d)
                return
            }
            len = l
            lenSoft = lastHeaderSoft
            S = HEADER_SYMBOLS + 2 * (l + cfg.nsym)
            state = .body
        }
        if state == .body, let d = demod, total >= endOf(d, S) + margin {
            while d.syms.count < S { demodNext(d, -1) }
            finishBody(d)
        }
    }

    /// 解 header（len、~len 共 4 個符號）。回傳 payload 長度；0 表示失敗。
    private func decodeHeader(_ dec: [SymbolDecision?], _ syms: [[Double]]) -> Int {
        let nib = [4, 5, 6, 7].map { dec[$0]!.value }
        let l = (nib[0] << 4) | nib[1]
        let nl = (nib[2] << 4) | nib[3]
        lastHeaderSoft = false
        if (l ^ nl) == 255 && l >= 1 && l <= cfg.maxLen { return l }
        if !opts.erasure { return 0 }
        let norm = [4, 5, 6, 7].map { normalizePowers(syms[$0][DATA_BASE...]) }
        var bestL = 0
        var bestScore = -Double.infinity
        for L in 1...cfg.maxLen {
            let want = [L >> 4, L & 15, (~L & 0xff) >> 4, ~L & 15]
            var mism = 0
            var score = 0.0
            for i in 0..<4 {
                if want[i] != nib[i] { mism += 1 }
                score += log(norm[i][want[i]] + 1e-9)
            }
            if mism <= 1 && score > bestScore {
                bestScore = score
                bestL = L
            }
        }
        lastHeaderSoft = bestL > 0
        return bestL
    }

    private func headerFailed(_ d: Demod) {
        stats.fail += 1
        onEvent(.failure(RxFailure(error: "header 不合法", stage: .header, cfg: cfg, start: d.p)))
        if opts.combining { registerFailure(d, nil, false) }
        reset(d.p + 4 * N)
    }

    // MARK: - 重送合併

    private func registerFailure(_ d: Demod, _ len: Int?, _ lenSoft: Bool) {
        let good = d.quality >= NOISE.combineMinQuality
        let nsym = cfg.nsym
        for e in store.candidates(d.p) {
            if jobs.count >= NOISE.combineMaxJobs { break }
            var L: Int
            var reserve = NOISE.erasureReserve
            if let len, let elen = e.len {
                if len != elen { continue }
                L = len
                if !lenSoft && !e.lenSoft { reserve = 0 }
            } else {
                // 至少一次 header 壞掉：兩次 header 功率相加後再判定
                let hs = combineSymbols(
                    d.syms[4..<8].map { normalizePowers($0[DATA_BASE...]) },
                    e.d.syms[4..<8].map { normalizePowers($0[DATA_BASE...]) })
                var fake: [[Double]] = [[], [], [], []]
                var decs: [SymbolDecision?] = [nil, nil, nil, nil]
                for h in hs {
                    var P = [Double](repeating: 0, count: NT)
                    for i in 0..<h.count { P[DATA_BASE + i] = h[i] }
                    fake.append(P)
                    decs.append(detector.decide(h[...]))
                }
                L = decodeHeader(decs, fake)
                if L == 0, let len { L = len }
                if L == 0, let elen = e.len { L = elen }
                if L == 0 { continue }
            }
            let S = HEADER_SYMBOLS + 2 * (L + nsym)
            if e.d.target < S { e.d.target = S }
            if e.d.syms.count < S && !background.contains(where: { $0 === e.d }) { background.append(e.d) }
            jobs.append(CombineJob(cur: d, other: e.d, len: L, reserve: reserve))
        }
        let paired = jobs.contains { $0.cur === d }
        if !good && !paired { return }
        if let len, good {
            d.target = HEADER_SYMBOLS + 2 * (len + nsym)
        } else {
            d.target = good ? maxSymbols : 0
        }
        for j in jobs where j.cur === d { d.target = max(d.target, HEADER_SYMBOLS + 2 * (j.len + nsym)) }
        if !background.contains(where: { $0 === d }) { background.append(d) }
        if good { store.put(FailedEntry(d: d, len: len, lenSoft: lenSoft, quality: d.quality)) }
    }

    /// 從暫存區、背景解調與合併工作中移除這些封包
    private func forget(_ list: [Demod]) {
        let ids = Set(list.map { ObjectIdentifier($0) })
        for d in list { store.remove(d) }
        background.removeAll { ids.contains(ObjectIdentifier($0)) }
        jobs.removeAll { ids.contains(ObjectIdentifier($0.cur)) || ids.contains(ObjectIdentifier($0.other)) }
    }

    /// 解碼成功後，移除暫存區中「同一則廣播」的失敗封包
    private func forgetMatching(_ payload: [Int]) {
        if store.size == 0 { return }
        let expected = frameSymbols(payload, cfg)
        var same: [Demod] = []
        for e in store.all() {
            var cmp = 0
            var eq = 0
            var j = PREAMBLE.count
            while j < expected.count && j < e.d.dec.count {
                if let dec = e.d.dec[j] {
                    cmp += 1
                    if DATA_BASE + dec.value == expected[j] { eq += 1 }
                }
                j += 1
            }
            if cmp >= 4 && eq * 2 >= cmp { same.append(e.d) }
        }
        if !same.isEmpty { forget(same) }
    }

    /// 背景解調失敗封包，並執行已就緒的合併工作
    private func runBackground() {
        if background.isEmpty && jobs.isEmpty { return }
        for d in background { while d.syms.count < d.target && ready(d) { demodNext(d, -1) } }
        background.removeAll { $0.syms.count >= $0.target }
        if jobs.isEmpty { return }
        var left: [CombineJob] = []
        for job in jobs {
            let S = HEADER_SYMBOLS + 2 * (job.len + cfg.nsym)
            if job.cur.syms.count < S || job.other.syms.count < S {
                if Double(buffer.total - job.cur.p) < Double(buffer.cap) * 0.9 { left.append(job) }
                continue
            }
            let a = bodySymbols(job.cur, S).map { normalizePowers($0) }
            let b = bodySymbols(job.other, S).map { normalizePowers($0) }
            if let r = tryRs(combineSymbols(a, b), job.reserve) {
                forget([job.cur, job.other])
                forgetMatching(r.data)
                emit(job.cur, S, r, true)
                return
            }
        }
        jobs = left
    }

    /// 取出 RS 碼字部分每個符號的 16 個資料頻道功率（可選擇白化）
    private func bodySymbols(_ d: Demod, _ S: Int) -> [[Double]] {
        var data = d.syms[PREAMBLE.count..<S].map { Array($0[DATA_BASE...]) }
        if opts.whitening { whiten(&data) }
        return Array(data[(HEADER_SYMBOLS - PREAMBLE.count)...])
    }

    /// 判定符號並 RS 解碼；失敗時以信心最低的位元組作為抹除再試
    private func tryRs(_ symbols: [[Double]], _ reserve: Int) -> RsDecodeResult? {
        let nsym = cfg.nsym
        let decs = symbols.map { detector.decide($0[...]) }
        var bytes: [Int] = []
        var conf: [Double] = []
        var i = 0
        while i + 1 < decs.count {
            bytes.append((decs[i].value << 4) | decs[i + 1].value)
            conf.append(min(decs[i].confidence, decs[i + 1].confidence))
            i += 2
        }
        if let r = try? rsDecode(bytes, nsym: nsym, reserve: reserve) { return r }
        if opts.erasure {
            let res = max(reserve, NOISE.erasureReserve)
            let order = conf.enumerated().sorted { x, y in
                x.element != y.element ? x.element < y.element : x.offset < y.offset
            }.map(\.offset)
            for f in NOISE.erasureSteps {
                if f > nsym - res { break }
                if let r = try? rsDecode(bytes, nsym: nsym, erasures: Array(order.prefix(f)), reserve: res) {
                    return r
                }
            }
        }
        return nil
    }

    private func finishBody(_ d: Demod) {
        let reserve = lenSoft ? NOISE.erasureReserve : 0
        if let r = tryRs(bodySymbols(d, S), reserve) {
            if opts.combining { forgetMatching(r.data) }
            emit(d, S, r, false)
        } else {
            stats.fail += 1
            onEvent(.failure(RxFailure(error: "RS 無法修正", stage: .body, cfg: cfg, start: d.p)))
            if opts.combining { registerFailure(d, len, lenSoft) }
        }
        reset(jsRound(d.pos))
    }

    private func emit(_ d: Demod, _ S: Int, _ r: RsDecodeResult, _ combined: Bool) {
        var q = 0.0
        var n = 0
        var j = PREAMBLE.count
        while j < S && j < d.syms.count {
            let P = d.syms[j]
            var sum = 1e-12
            var mx = 0.0
            for i in 0..<NT {
                sum += P[i]
                if i >= DATA_BASE && P[i] > mx { mx = P[i] }
            }
            q += mx / sum
            n += 1
            j += 1
        }
        stats.ok += 1
        if combined { stats.combined += 1 }
        let off = (d.alpha - 1) * fRef
        if let table {
            let offs = table.offsets
            var bi = 0
            for i in 1..<offs.count where abs(offs[i] - off) < abs(offs[bi] - off) { bi = i }
            lastOffsetIdx = bi
        }
        let msg = RxMessage(
            payload: r.data.map { UInt8($0) },
            fixed: r.fixed,
            erasures: r.erasures,
            quality: n > 0 ? q / Double(n) : 0,
            combined: combined,
            offsetHz: off,
            score: d.score,
            cfg: cfg,
            start: d.p,
            end: jsRound(Double(d.p) + Double(S * N) / (opts.doppler ? d.alpha : 1)))
        onEvent(.message(msg))
    }

    private func reset(_ until: Int) {
        state = .search
        quietUntil = until
        clearHist()
        demod = nil
    }
}

/// 封包內頻道白化：以各頻道功率的低百分位數估計背景，扣除高出噪音底的部分
public func whiten(_ data: inout [[Double]]) {
    if data.count < 8 { return }
    let nCh = data[0].count
    var bg = [Double](repeating: 0, count: nCh)
    let q = Int(Double(data.count) * NOISE.whitenPercentile)
    var floor = Double.infinity
    for i in 0..<nCh {
        let vals = data.map { $0[i] }.sorted()
        bg[i] = vals[q]
        if bg[i] > 0 { floor = min(floor, bg[i]) }
    }
    if !floor.isFinite { return }
    for j in 0..<data.count {
        for i in 0..<nCh { data[j][i] = max(data[j][i] - (bg[i] - floor), floor * 0.01) }
    }
}
