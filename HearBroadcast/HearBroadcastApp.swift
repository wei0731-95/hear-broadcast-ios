// 聽見廣播 iOS App：乘客端。車站喇叭送出人耳聽不到的高頻聲波（19.5～20.35 kHz），
// 手機收到後即時顯示中文、English、日本語、한국어、台語、客語字幕。

import SwiftData
import SwiftUI
import UserNotifications

@main
struct HearBroadcastApp: App {
    @State private var settings: AppSettings
    @State private var templates: TemplateStore
    @State private var receiver: ReceiverService
    private let container: ModelContainer
    private let notificationDelegate = NotificationDelegate()

    init() {
        let s = AppSettings()
        let t = TemplateStore()
        _settings = State(initialValue: s)
        _templates = State(initialValue: t)
        _receiver = State(initialValue: ReceiverService(settings: s, templates: t))
        container = try! ModelContainer(for: HistoryRecord.self)
        UNUserNotificationCenter.current().delegate = notificationDelegate
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(templates)
                .environment(receiver)
                .task {
                    receiver.attach(container.mainContext)
                    // 截圖與展示用：以 -HBDemo 啟動時直接進入示範模式
                    if ProcessInfo.processInfo.arguments.contains("-HBDemo") { await receiver.startDemo() }
                    // 有網路時順便檢查模板庫更新（失敗不影響使用）
                    await templates.checkForUpdate()
                }
        }
        .modelContainer(container)
    }
}

struct RootView: View {
    @Environment(ReceiverService.self) private var receiver

    var body: some View {
        @Bindable var receiver = receiver
        TabView {
            ReceiveView()
                .tabItem { Label("接收", systemImage: "ear.and.waveform") }
            HistoryView()
                .tabItem { Label("紀錄", systemImage: "clock.arrow.circlepath") }
            DiagnosticsView()
                .tabItem { Label("診斷", systemImage: "waveform.path.ecg") }
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
        }
        .fullScreenCover(item: $receiver.emergency) { a in
            EmergencyView(announcement: a) { receiver.emergency = nil }
        }
    }
}
