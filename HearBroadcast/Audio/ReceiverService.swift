// 接收端控制中心：麥克風 → DSP 解調 → 協定 v2 → 去重／月台篩選 → 字幕看板、歷史紀錄、通知、Live Activity。
// 乘客模式與硬體診斷共用同一支麥克風，一次只能跑一種。

import Foundation
import HearKit
import Observation
import SwiftData
import UIKit
import os

private let log = Logger(subsystem: "com.hearbroadcast.app", category: "history")

@MainActor
@Observable
final class ReceiverService {
    enum Purpose: Equatable {
        case passenger
        case diagnostics(ModemConfig)
    }

    // MARK: 狀態（給畫面用）

    private(set) var purpose: Purpose?
    private(set) var isStarting = false
    private(set) var errorMessage: String?
    /// 被來電等中斷、暫停收音
    private(set) var interrupted = false
    private(set) var locked: ModemConfig?
    private(set) var level: LevelInfo?
    private(set) var spectrum: SpectrumFrame?
    private(set) var sampleRate: Double = 0

    /// 看板上的最新一則
    private(set) var latest: Announcement?
    /// 每收到新的一則就 +1（看板閃爍動畫）
    private(set) var flashToken = 0
    /// 尚未按「我知道了」的緊急廣播
    var emergency: Announcement? {
        didSet { if emergency == nil { alarm.stop() } }
    }
    private(set) var session: [Announcement] = []
    private(set) var stationId: Int?
    private(set) var currentPlatform: Int?
    private(set) var otherStation: Int?
    /// 收到比手機上更新的模板庫版本
    private(set) var packOutdated = false

    var isRunning: Bool { purpose != nil && !isStarting }
    var isPassengerRunning: Bool { purpose == .passenger && !isStarting }

    // MARK: 相依

    private let settings: AppSettings
    private let templates: TemplateStore
    private var modelContext: ModelContext?
    private let mic = MicCapture()
    private let dsp = DSPEngine()
    private let inbox = Inbox()
    private let liveActivity = LiveActivityManager()
    private let alarm = EmergencyAlarm()
    private var tick: Timer?

    init(settings: AppSettings, templates: TemplateStore) {
        self.settings = settings
        self.templates = templates
        dsp.onEvent = { [weak self] e in self?.handle(e) }
        dsp.onLevel = { [weak self] l in self?.level = l }
        dsp.onLock = { [weak self] c in self?.locked = c }
        dsp.onSpectrum = { [weak self] f in self?.spectrum = f }
        mic.onInterruption = { [weak self] resumed in self?.interrupted = !resumed }
        mic.onFormatChange = { [weak self] fs in self?.reconfigure(fs: fs) }
        liveActivity.endStale()
    }

    func attach(_ context: ModelContext) { modelContext = context }

    var translator: PackTranslator { PackTranslator(pack: templates.pack, station: templates.station(stationId)) }

    func render(_ msg: BroadcastMessage, _ lang: Lang) -> Translation {
        if let t = translator.translate(msg, lang) { return t }
        return Translation(text: String(localized: "未知的模板 #\(msg.templateId ?? 0)（模板庫可能需要更新）"), needsReview: false, original: true)
    }

    // MARK: 開始／停止

    func start(_ p: Purpose) async {
        if purpose != nil { stop() }
        errorMessage = nil
        isStarting = true
        defer { isStarting = false }
        guard await MicCapture.requestPermission() else {
            errorMessage = MicError.denied.errorDescription
            return
        }
        purpose = p
        do {
            try mic.start { [dsp] samples in dsp.push(samples) }
        } catch {
            purpose = nil
            errorMessage = error.localizedDescription
            return
        }
        reconfigure(fs: mic.sampleRate)
        await didStart(p)
    }

    private func didStart(_ p: Purpose) async {
        interrupted = false
        UIApplication.shared.isIdleTimerDisabled = p != .passenger || settings.keepScreenOn
        if p == .passenger {
            inbox.setPlatformMode(settings.platformMode, manualPlatform: settings.manualPlatform)
            if settings.notifications { _ = await Notifier.requestAuthorization() }
            if settings.liveActivity { liveActivity.start(status: statusLine) }
            tick = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshPlatform() }
            }
        }
    }

    // MARK: 示範模式

    /// 示範模式中（不使用麥克風）
    private(set) var isDemo = false
    private var demoTask: Task<Void, Never>?

    /// 示範模式：手機自己產生高頻廣播訊號（與站務端相同的調變），直接送進解碼器。
    /// 不經過喇叭與麥克風，用來確認解碼、字幕、紀錄、緊急畫面與動態島，也方便沒有器材時展示。
    func startDemo() async {
        if purpose != nil { stop() }
        errorMessage = nil
        purpose = .passenger
        isDemo = true
        let fs = 48000.0
        reconfigure(fs: fs)
        await didStart(.passenger)
        let cfg = settings.manualConfig ?? DEFAULTS
        let station = templates.stations.stations.first?.stationId ?? 1
        let pv = templates.pack.packVersion
        // 與站務端相同：每則送兩次（重送合併），中間間隔 2 秒
        let script: [BroadcastMessage] = [
            .init(stationId: station, platform: 1, seq: 101, body: .template(packVersion: pv, templateId: 3, p1: 6, p2: 0)),
            .init(stationId: station, platform: 1, seq: 102, body: .template(packVersion: pv, templateId: 1, p1: 7, p2: 10)),
            .init(stationId: station, platform: 0, seq: 103, body: .template(packVersion: pv, templateId: 10, p1: 2, p2: 0)),
        ]
        demoTask = Task { [dsp] in
            var gen = SystemRandomNumberGenerator()
            func noise(_ n: Int) -> [Float] { (0..<n).map { _ in Float.random(in: -0.004...0.004, using: &gen) } }
            func feed(_ x: [Float]) async -> Bool {
                var i = 0
                while i < x.count {
                    if Task.isCancelled { return false }
                    let end = min(x.count, i + 4096)
                    dsp.push(Array(x[i..<end]))
                    i = end
                    try? await Task.sleep(for: .seconds(4096 / fs))
                }
                return true
            }
            guard await feed(noise(Int(fs))) else { return }
            for m in script {
                guard let payload = try? encodeMessage(m) else { continue }
                let sig = synthesize(payload.map(Int.init), cfg, fs: fs, amp: 0.6)
                // 喇叭到手機的衰減＋背景噪音
                let rx = zip(sig, noise(sig.count)).map { $0 * 0.05 + $1 }
                for _ in 0..<2 {
                    guard await feed(rx), await feed(noise(Int(2 * fs))) else { return }
                }
                guard await feed(noise(Int(3 * fs))) else { return }
            }
            while await feed(noise(Int(fs))) {}
        }
    }

    func stop() {
        alarm.stop()
        demoTask?.cancel()
        demoTask = nil
        isDemo = false
        mic.stop()
        dsp.reset()
        tick?.invalidate()
        tick = nil
        liveActivity.end()
        UIApplication.shared.isIdleTimerDisabled = false
        purpose = nil
        level = nil
        spectrum = nil
        locked = nil
        interrupted = false
    }

    private func reconfigure(fs: Double) {
        sampleRate = fs
        switch purpose {
        case .passenger: dsp.configure(fs: fs, manual: settings.manualConfig, spectrum: false)
        case .diagnostics(let c): dsp.configure(fs: fs, manual: c, spectrum: true)
        case nil: break
        }
        if case .diagnostics(let c) = purpose { locked = c } else { locked = settings.manualConfig }
    }

    func setPlatformMode(_ mode: PlatformMode, manual: Int) {
        settings.platformMode = mode
        settings.manualPlatform = manual
        inbox.setPlatformMode(mode, manualPlatform: manual)
        refreshPlatform()
    }

    /// 清除本次接收（換站時）
    func clearSession() {
        inbox.reset()
        session = []
        latest = nil
        stationId = nil
        otherStation = nil
        refreshPlatform()
    }

    private func refreshPlatform() {
        currentPlatform = inbox.currentPlatform(.now)
    }

    var statusLine: String {
        if settings.platformMode == .manual { return String(localized: "手動：第 \(settings.manualPlatform) 月台") }
        if let p = currentPlatform { return String(localized: "目前判斷您在第 \(p) 月台") }
        return String(localized: "自動判斷（尚無資料）")
    }

    // MARK: 收到解碼結果

    private func handle(_ e: RxEvent) {
        guard purpose == .passenger, case .message(let m) = e, let msg = try? decodeMessage(m.payload) else { return }
        if case let .template(pv, _, _, _) = msg.body, isNewerPack(pv, templates.pack.packVersion) {
            if !packOutdated { Task { await templates.checkForUpdate() } }
            packOutdated = true
        }
        let isEmergency = translator.isEmergency(msg)
        let meta = ReceiveMeta(quality: m.quality, fixed: m.fixed, combined: m.combined, emergency: isEmergency)
        let (status, announcement) = inbox.receive(msg, meta: meta, now: .now)
        stationId = inbox.stationId
        otherStation = inbox.otherStation
        refreshPlatform()
        guard status == .new, let a = announcement else { return }
        session = inbox.history
        save(a)
        guard a.shown else { return }
        latest = a
        flashToken += 1
        let tr = render(msg, settings.lang)
        let label = isEmergency ? String(localized: "緊急廣播") : platformLabel(msg.platform)
        if isEmergency { emergency = a }
        let foreground = UIApplication.shared.applicationState == .active
        if isEmergency && settings.emergencyVibration {
            alarm.start(background: settings.emergencyVibrationBackground)
        } else if settings.haptics && foreground {
            if isEmergency { Haptics.emergency() } else { Haptics.normal() }
        }
        if !foreground && settings.notifications {
            Notifier.post(title: label, body: tr.text, emergency: isEmergency)
        }
        liveActivity.update(.init(
            text: tr.text, platformLabel: label, platform: msg.platform, receivedAt: a.at,
            emergency: isEmergency, status: statusLine))
        if isEmergency {
            UIAccessibility.post(notification: .announcement, argument: "\(label)：\(tr.text)")
        }
    }

    private func save(_ a: Announcement) {
        guard let ctx = modelContext else { return }
        ctx.insert(HistoryRecord(a))
        do {
            // 先存檔：還沒存的新資料在查詢時不受 fetchOffset 影響，會被誤當成「超過上限」刪掉
            try ctx.save()
            // 超過上限時刪除最舊的
            guard try ctx.fetchCount(FetchDescriptor<HistoryRecord>()) > PERSISTED_HISTORY_LIMIT else { return }
            var fd = FetchDescriptor<HistoryRecord>(sortBy: [SortDescriptor(\.receivedAt, order: .reverse)])
            fd.fetchOffset = PERSISTED_HISTORY_LIMIT
            for r in try ctx.fetch(fd) { ctx.delete(r) }
            try ctx.save()
        } catch {
            log.error("history save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
