// 觸覺回饋、本地通知、Live Activity（動態島＋鎖定畫面）。

import ActivityKit
import AudioToolbox
import CoreHaptics
import Foundation
import UIKit
import UserNotifications
import os

private let alarmLog = Logger(subsystem: "com.hearbroadcast.app", category: "alarm")

// MARK: - 觸覺回饋

@MainActor
enum Haptics {
    private static var engine: CHHapticEngine?

    static func normal() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// 持續震動的一輪：400 ms 震、200 ms 停、400 ms 震（之後停 600 ms 由計時器控制）
    static func emergencyBurst() {
        play([(0.0, 0.4), (0.6, 0.4)])
    }

    /// 緊急廣播（只震一次）：與網頁版相同的節奏 400-200-400-200-800 ms，強度最大
    static func emergency() {
        play([(0.0, 0.4), (0.6, 0.4), (1.2, 0.8)])
    }

    private static func play(_ segments: [(Double, Double)]) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            return
        }
        do {
            if engine == nil {
                engine = try CHHapticEngine()
                engine?.resetHandler = { try? engine?.start() }
            }
            try engine?.start()
            let strong = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.8),
            ]
            let events = segments.map { t, d in
                CHHapticEvent(eventType: .hapticContinuous, parameters: strong, relativeTime: t, duration: d)
            }
            let player = try engine?.makePlayer(with: CHHapticPattern(events: events, parameters: []))
            try player?.start(atTime: 0)
        } catch {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}

// MARK: - 緊急持續震動

/// 緊急廣播：每 1.6 秒震一輪（長－短停－長），直到按「我知道了」，最多 5 分鐘（手機放口袋忘了關時不會一直耗電）。
/// 前景用 Core Haptics（強度最大）；鎖定螢幕或在背景時 Core Haptics 不會動作，
/// 改用系統震動（實驗做法：靠接收中持續錄音讓 App 保持執行，iOS 沒有正式保證一定會震）。
@MainActor
final class EmergencyAlarm {
    static let period: TimeInterval = 1.6
    static let maxDuration: TimeInterval = 5 * 60

    private var timer: Timer?
    private var allowBackground = true
    private var startedAt = Date.distantPast
    private(set) var isActive = false

    func start(background: Bool) {
        allowBackground = background
        guard !isActive else { return }
        isActive = true
        startedAt = .now
        alarmLog.info("emergency vibration start (background: \(background, privacy: .public))")
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: Self.period, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        if isActive { alarmLog.info("emergency vibration stop") }
        timer?.invalidate()
        timer = nil
        isActive = false
    }

    private func tick() {
        guard Date.now.timeIntervalSince(startedAt) < Self.maxDuration else {
            alarmLog.info("emergency vibration reached 5 min limit")
            stop()
            return
        }
        alarmLog.debug("tick")
        if UIApplication.shared.applicationState == .active {
            Haptics.emergencyBurst()
        } else if allowBackground {
            // 系統震動一次約 0.4 秒；連續兩次 → 長震
            AudioServicesPlayAlertSoundWithCompletion(kSystemSoundID_Vibrate) {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
    }
}

// MARK: - 本地通知

enum Notifier {
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// App 在背景時收到廣播
    static func post(title: String, body: String, emergency: Bool) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.interruptionLevel = emergency ? .timeSensitive : .active
        c.threadIdentifier = emergency ? "emergency" : "broadcast"
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

/// App 在前景時不顯示橫幅（畫面上已經有字幕看板），只在背景時跳出
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.list]
    }
}

// MARK: - Live Activity

@MainActor
final class LiveActivityManager {
    private var activity: Activity<BroadcastActivityAttributes>?

    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(status: String) {
        guard isAvailable, activity == nil else { return }
        let state = BroadcastActivityAttributes.ContentState(
            text: "", platformLabel: "", platform: nil, receivedAt: nil, emergency: false, status: status)
        activity = try? Activity.request(
            attributes: BroadcastActivityAttributes(startedAt: .now),
            content: .init(state: state, staleDate: nil))
    }

    /// 靜默更新（提醒交給本地通知，避免重複響兩次）
    func update(_ state: BroadcastActivityAttributes.ContentState) {
        guard let activity else { return }
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// App 被系統結束後重新開啟時，清掉殘留的 Live Activity
    func endStale() {
        for a in Activity<BroadcastActivityAttributes>.activities where a.id != activity?.id {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
