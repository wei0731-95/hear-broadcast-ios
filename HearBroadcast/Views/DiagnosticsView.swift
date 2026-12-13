// 硬體診斷（接收端）：即時頻譜、18 頻道能量、同步分數，以及搭配網頁站務端掃頻的頻段建議。

import Charts
import HearKit
import SwiftUI

struct DiagnosticsView: View {
    @Environment(ReceiverService.self) private var receiver
    @State private var band = 0
    @State private var phase: Phase = .idle
    @State private var result: (m: [BandMeasurement], advice: ChannelAdvice)?
    @State private var confirmStopPassenger = false

    enum Phase { case idle, noise, listen, done }

    /// 掃頻：網頁站務端「硬體診斷」播放 17 → 21 kHz、6 秒
    private static let sweepSec = 6.0
    private static let measureFreqs = (0..<13).map { 18000 + Double($0) * 250 }

    private var cfg: ModemConfig { CANDIDATES[band] }
    private var running: Bool {
        if case .diagnostics = receiver.purpose { return !receiver.isStarting }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("顯示的頻段", selection: $band) {
                        ForEach(CANDIDATES.indices, id: \.self) { i in Text(verbatim: bandLabel(CANDIDATES[i])).tag(i) }
                    }
                    .disabled(running)
                    if running {
                        Button("停止", role: .destructive) { receiver.stop() }
                    } else {
                        Button("開始接收") {
                            if receiver.isPassengerRunning { confirmStopPassenger = true } else { start() }
                        }
                    }
                    if let err = receiver.errorMessage, !running {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("接收端（手機）")
                } footer: {
                    Text("先用掃頻確認這組喇叭和手機能用哪些高頻頻段。發送端請在筆電開啟網頁版的「硬體診斷」。")
                }

                Section {
                    Button("開始示範") {
                        Task { await receiver.startDemo() }
                    }
                    .disabled(receiver.isDemo)
                } header: {
                    Text("示範模式（不需喇叭）")
                } footer: {
                    Text("手機自己產生四則高頻廣播訊號（與站務端相同的調變與防偽），直接送進解碼器，不經過喇叭與麥克風：兩則一般廣播、一則沒有令牌的偽造廣播（會被隱藏），以及附數位簽章的緊急廣播。用來確認解碼、驗證、字幕、紀錄、緊急畫面與動態島都正常，也方便沒有器材時展示。開始後請切到「接收」頁。")
                }

                if running {
                    Section {
                        SpectrumChart(frame: receiver.spectrum, cfg: cfg)
                            .frame(height: 200)
                    } header: {
                        Text("16～22 kHz 即時頻譜")
                    } footer: {
                        Text("黃色區域為目前頻段。取樣率 \(Int(receiver.sampleRate)) Hz。")
                    }

                    Section {
                        ChannelBars(powersDb: receiver.level?.powersDb, cfg: cfg)
                            .frame(height: 140)
                        LabeledContent("同步分數", value: (receiver.level?.score ?? 0).formatted(.number.precision(.fractionLength(2))))
                        LabeledContent("成功／失敗", value: "\(receiver.level?.stats.ok ?? 0)／\(receiver.level?.stats.fail ?? 0)")
                    } header: {
                        Text("18 頻道能量")
                    } footer: {
                        Text("橘色為同步音 A、B；藍色為 16 個資料頻道。")
                    }
                }

                Section {
                    Text("找出「這組喇叭＋手機」可用的最高頻段。步驟：按「開始量測」→ 先量 1.5 秒背景噪音 → 看到「請播放掃頻」後，在筆電按「播放 17 → 21 kHz 掃頻」。")
                        .font(.footnote)
                    Button("開始量測") { Task { await measure() } }
                        .disabled(!running || phase == .noise || phase == .listen)
                    switch phase {
                    case .noise:
                        Label("量測背景噪音中，請保持安靜…", systemImage: "ear")
                    case .listen:
                        Label("請現在在筆電播放掃頻（約 12 秒後自動結束）", systemImage: "speaker.wave.3")
                            .foregroundStyle(.orange)
                    default:
                        EmptyView()
                    }
                    if let result {
                        ResponseChart(m: result.m, advice: result.advice)
                            .frame(height: 200)
                        adviceText(result.advice)
                        ForEach(result.advice.bands, id: \.f0) { b in
                            LabeledContent {
                                Text(b.worstMarginDb.isFinite ? "最低高於噪音 \(b.worstMarginDb.formatted(.number.precision(.fractionLength(1)))) dB" : "—")
                            } label: {
                                Label {
                                    Text(verbatim: "\((b.f0 / 1000).formatted()) kHz")
                                } icon: {
                                    Image(systemName: b.ok ? "checkmark.circle.fill" : "xmark.circle")
                                        .foregroundStyle(b.ok ? .green : .secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("頻段建議")
                } footer: {
                    if !running { Text("請先在上方按「開始接收」。") }
                }
            }
            .navigationTitle("硬體診斷")
            .confirmationDialog("乘客接收正在使用麥克風", isPresented: $confirmStopPassenger, titleVisibility: .visible) {
                Button("停止乘客接收並開始診斷") { start() }
            }
        }
    }

    private func start() {
        result = nil
        phase = .idle
        Task { await receiver.start(.diagnostics(cfg)) }
    }

    @ViewBuilder private func adviceText(_ a: ChannelAdvice) -> some View {
        if let f0 = a.f0 {
            let worst = a.bands.first { $0.f0 == f0 }?.worstMarginDb ?? 0
            Text("建議頻段：\((f0 / 1000).formatted()) kHz。整個頻段都高於噪音 \(Int(a.minMarginDb)) dB 以上（最低 \(worst.formatted(.number.precision(.fractionLength(1)))) dB）。")
                .foregroundStyle(.green)
        } else {
            Text("沒有任何頻段全部高於噪音 \(Int(a.minMarginDb)) dB：請調高音量、換用高音較好的喇叭，或讓手機靠近一點。")
                .foregroundStyle(.orange)
        }
    }

    /// 量測：1.5 秒背景噪音平均 → 12 秒內掃頻的最大值
    private func measure() async {
        result = nil
        var noiseSum = [Double](repeating: 0, count: Self.measureFreqs.count)
        var noiseFrames = 0
        var peak = [Double](repeating: -140, count: Self.measureFreqs.count)
        phase = .noise
        let noiseEnd = Date.now.addingTimeInterval(1.5)
        while Date.now < noiseEnd {
            if let lv = levels() {
                for i in lv.indices { noiseSum[i] += lv[i] }
                noiseFrames += 1
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        phase = .listen
        let listenEnd = Date.now.addingTimeInterval(Self.sweepSec + 6)
        while Date.now < listenEnd {
            guard running else { phase = .idle; return }
            if let lv = levels() { for i in lv.indices { peak[i] = max(peak[i], lv[i]) } }
            try? await Task.sleep(for: .milliseconds(80))
        }
        let n = Double(max(1, noiseFrames))
        let m = Self.measureFreqs.indices.map { i in
            BandMeasurement(freq: Self.measureFreqs[i], levelDb: peak[i], noiseDb: noiseFrames > 0 ? noiseSum[i] / n : -140)
        }
        result = (m, adviseBand(m))
        phase = .done
    }

    /// 目前頻譜在 13 個量測頻率附近（±30 Hz）的最大值
    private func levels() -> [Double]? {
        guard let f = receiver.spectrum else { return nil }
        return Self.measureFreqs.map { target in
            var m = -140.0
            for (i, hz) in f.freqs.enumerated() where abs(hz - target) <= 30 { m = max(m, f.db[i]) }
            return m
        }
    }
}

private struct SpectrumChart: View {
    let frame: SpectrumFrame?
    let cfg: ModemConfig

    var body: some View {
        Chart {
            RectangleMark(
                xStart: .value("起", (cfg.f0 - cfg.df / 2) / 1000),
                xEnd: .value("迄", (cfg.f0 + 17.5 * cfg.df) / 1000))
                .foregroundStyle(.yellow.opacity(0.2))
            if let frame {
                ForEach(frame.freqs.indices, id: \.self) { i in
                    LineMark(x: .value("kHz", frame.freqs[i] / 1000), y: .value("dB", max(-140, frame.db[i])))
                        .interpolationMethod(.linear)
                        .lineStyle(.init(lineWidth: 1))
                }
            }
        }
        .chartXScale(domain: 16...22)
        .chartYScale(domain: -140 ... -10)
        .chartXAxisLabel("kHz")
        .chartYAxisLabel("dB")
        .accessibilityLabel(Text("16～22 kHz 即時頻譜"))
    }
}

private struct ChannelBars: View {
    let powersDb: [Double]?
    let cfg: ModemConfig

    var body: some View {
        let p = powersDb ?? [Double](repeating: -120, count: NT)
        let top = p.max() ?? 0
        Chart {
            ForEach(0..<NT, id: \.self) { i in
                BarMark(x: .value("頻道", i), y: .value("相對 dB", max(1, 50 + (p[i] - top))))
                    .foregroundStyle(i < DATA_BASE ? Color.orange : Color.blue)
                    .accessibilityLabel(Text(verbatim: "\(Int(cfg.f0 + Double(i) * cfg.df)) Hz"))
                    .accessibilityValue(Text(verbatim: "\(Int(p[i])) dB"))
            }
        }
        .chartYScale(domain: 0...50)
        .chartYAxis(.hidden)
        .chartXAxis(.hidden)
    }
}

private struct ResponseChart: View {
    let m: [BandMeasurement]
    let advice: ChannelAdvice

    var body: some View {
        Chart {
            ForEach(advice.bands, id: \.f0) { b in
                RectangleMark(xStart: .value("起", b.f0 / 1000), xEnd: .value("迄", (b.f0 + 850) / 1000))
                    .foregroundStyle(b.ok ? Color.green.opacity(0.12) : Color.red.opacity(0.06))
            }
            ForEach(m, id: \.freq) { p in
                LineMark(x: .value("kHz", p.freq / 1000), y: .value("dB", p.noiseDb), series: .value("曲線", "噪音"))
                    .foregroundStyle(.gray)
                    .lineStyle(.init(lineWidth: 2, dash: [4, 4]))
                LineMark(x: .value("kHz", p.freq / 1000), y: .value("dB", p.levelDb), series: .value("曲線", "掃頻"))
                    .foregroundStyle(.blue)
                    .lineStyle(.init(lineWidth: 3))
            }
        }
        .chartXScale(domain: 18...21)
        .chartXAxisLabel("kHz")
        .chartYAxisLabel("dB")
        .accessibilityLabel(Text("頻率響應圖：藍線為掃頻時的接收強度，虛線為背景噪音"))
    }
}
