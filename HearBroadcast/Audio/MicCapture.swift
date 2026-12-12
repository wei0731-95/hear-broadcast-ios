// 麥克風擷取：AVAudioSession＋AVAudioEngine。
//
// - mode = .measurement：關掉系統的自動增益、降噪與高通濾波（這些處理會把 19.5 kHz 以上的訊號當成噪音）。
// - 固定用內建麥克風：藍牙耳機麥克風（HFP）只有 8～16 kHz 取樣，收不到高頻。
// - .mixWithOthers：不打斷使用者正在聽的音樂。
// - 搭配 Info.plist 的 UIBackgroundModes = audio，鎖定螢幕或切到其他 App 時仍持續收音。

import AVFoundation
import Foundation

enum MicError: LocalizedError {
    case denied
    case noInput
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .denied: String(localized: "麥克風權限被拒絕，請到「設定」允許「聽見廣播」使用麥克風。")
        case .noInput: String(localized: "找不到麥克風。")
        case .failed(let m): String(localized: "無法開啟麥克風：\(m)")
        }
    }
}

final class MicCapture {
    typealias Handler = (_ samples: [Float]) -> Void

    private let engine = AVAudioEngine()
    private(set) var sampleRate: Double = 0
    private var handler: Handler?
    private var observers: [NSObjectProtocol] = []
    /// 被系統中斷（來電等）或音訊路徑改變時通知（true = 已自動恢復）
    var onInterruption: ((_ resumed: Bool) -> Void)?
    /// 取樣率改變（例如接上耳機）時通知，接收端要用新的取樣率重建
    var onFormatChange: ((_ sampleRate: Double) -> Void)?

    var isRunning: Bool { engine.isRunning }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// 開始收音；handler 在音訊執行緒呼叫，請盡快轉送
    func start(_ handler: @escaping Handler) throws {
        guard AVAudioApplication.shared.recordPermission == .granted else { throw MicError.denied }
        self.handler = handler
        try configureSession()
        try startEngine()
        observe()
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        handler = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureSession() throws {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker])
            try? s.setPreferredSampleRate(48000)
            // iOS 預設在錄音時把震動與系統音效靜音；緊急廣播需要震動，所以要打開
            try? s.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try s.setActive(true)
            if let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? s.setPreferredInput(mic)
            }
        } catch {
            throw MicError.failed(error.localizedDescription)
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInput }
        sampleRate = format.sampleRate
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
            self?.handler?(samples)
        }
        engine.prepare()
        do { try engine.start() } catch { throw MicError.failed(error.localizedDescription) }
    }

    private func restart() {
        let old = sampleRate
        engine.stop()
        do {
            try configureSession()
            try startEngine()
            if sampleRate != old { onFormatChange?(sampleRate) }
            onInterruption?(true)
        } catch {
            onInterruption?(false)
        }
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self.onInterruption?(false)
            } else {
                self.restart()
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restart()
        })
    }
}
