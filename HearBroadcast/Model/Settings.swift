// 使用者設定（UserDefaults），以 @Observable 提供給 SwiftUI。

import Foundation
import HearKit
import Observation

@MainActor
@Observable
final class AppSettings {
    private let d = UserDefaults.standard

    /// 字幕語言（預設依系統語言）
    var lang: Lang {
        didSet { d.set(lang.rawValue, forKey: "rx.lang") }
    }
    /// 字級 1～3
    var fontSize: Int {
        didSet { d.set(fontSize, forKey: "rx.fontSize") }
    }
    /// -1 = 自動偵測；否則為 CANDIDATES 的 index
    var band: Int {
        didSet { d.set(band, forKey: "rx.band") }
    }
    var platformMode: PlatformMode {
        didSet { d.set(platformMode.rawValue, forKey: "rx.platformMode") }
    }
    var manualPlatform: Int {
        didSet { d.set(manualPlatform, forKey: "rx.manualPlatform") }
    }
    /// 在背景時收到廣播推播通知
    var notifications: Bool {
        didSet { d.set(notifications, forKey: "notify.enabled") }
    }
    /// 接收中顯示 Live Activity（動態島、鎖定畫面）
    var liveActivity: Bool {
        didSet { d.set(liveActivity, forKey: "notify.liveActivity") }
    }
    /// 觸覺回饋
    var haptics: Bool {
        didSet { d.set(haptics, forKey: "notify.haptics") }
    }
    /// 緊急廣播時持續震動，直到按「我知道了」
    var emergencyVibration: Bool {
        didSet { d.set(emergencyVibration, forKey: "notify.emergencyVibration") }
    }
    /// 鎖定螢幕或在背景時也持續震動（實驗）
    var emergencyVibrationBackground: Bool {
        didSet { d.set(emergencyVibrationBackground, forKey: "notify.emergencyVibrationBackground") }
    }
    /// 接收時保持螢幕常亮（聽障者盯著字幕看時不會自動鎖定）
    var keepScreenOn: Bool {
        didSet { d.set(keepScreenOn, forKey: "rx.keepScreenOn") }
    }

    init() {
        d.register(defaults: [
            "rx.fontSize": 2, "rx.band": -1, "rx.manualPlatform": 1,
            "notify.enabled": true, "notify.liveActivity": true, "notify.haptics": true, "rx.keepScreenOn": true,
            "notify.emergencyVibration": true, "notify.emergencyVibrationBackground": true,
        ])
        // 之前選了台語或客語的話改回中文
        let saved = Lang(rawValue: d.string(forKey: "rx.lang") ?? "")
        lang = saved.map { Lang.captionLanguages.contains($0) ? $0 : .zh } ?? Lang.preferred()
        fontSize = min(3, max(1, d.integer(forKey: "rx.fontSize")))
        band = d.integer(forKey: "rx.band")
        platformMode = PlatformMode(rawValue: d.string(forKey: "rx.platformMode") ?? "") ?? .auto
        manualPlatform = max(1, d.integer(forKey: "rx.manualPlatform"))
        notifications = d.bool(forKey: "notify.enabled")
        liveActivity = d.bool(forKey: "notify.liveActivity")
        haptics = d.bool(forKey: "notify.haptics")
        keepScreenOn = d.bool(forKey: "rx.keepScreenOn")
        emergencyVibration = d.bool(forKey: "notify.emergencyVibration")
        emergencyVibrationBackground = d.bool(forKey: "notify.emergencyVibrationBackground")
    }

    /// 手動頻段設定（nil = 自動偵測）
    var manualConfig: ModemConfig? {
        CANDIDATES.indices.contains(band) ? CANDIDATES[band] : nil
    }
}

/// 頻段的顯示文字，例如「19.5 kHz・標準」
func bandLabel(_ c: ModemConfig) -> String {
    let khz = (c.f0 / 1000).formatted(.number.precision(.fractionLength(0...1)))
    let mode = c.isStandard ? String(localized: "標準") : String(localized: "穩定")
    let low = c.isLowBand ? String(localized: "（低頻段）") : ""
    return "\(khz) kHz・\(mode)\(low)"
}

/// 月台的顯示文字
func platformLabel(_ p: Int) -> String {
    p == 0 ? String(localized: "全站") : String(localized: "第 \(p) 月台")
}
