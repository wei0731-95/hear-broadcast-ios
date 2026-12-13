// 設定：通知、Live Activity、觸覺回饋、字幕、模板庫更新、關於。

import HearKit
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates

    private var utcDay: Date.FormatStyle {
        var f = Date.FormatStyle.dateTime.year().month().day()
        f.timeZone = TimeZone(identifier: "UTC")!
        return f
    }
    @State private var notifStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("字幕語言", selection: $settings.lang) {
                        ForEach(Lang.captionLanguages) { l in Text(verbatim: l.label).tag(l) }
                    }
                    Picker("字級", selection: $settings.fontSize) {
                        Text("小").tag(1)
                        Text("中").tag(2)
                        Text("大").tag(3)
                    }
                    Toggle("接收時保持螢幕常亮", isOn: $settings.keepScreenOn)
                } header: {
                    Text("字幕")
                } footer: {
                    Text("介面語言跟隨 iPhone 的語言設定，可在「設定 › 聽見廣播 › 語言」更改。")
                }

                Section {
                    Toggle("在背景時推播通知", isOn: $settings.notifications)
                        .onChange(of: settings.notifications) { _, on in
                            if on { Task { _ = await Notifier.requestAuthorization(); await refreshStatus() } }
                        }
                    if settings.notifications && notifStatus == .denied {
                        Button("通知權限已關閉，前往「設定」開啟") { openSettings() }
                            .font(.footnote)
                    }
                    Toggle("動態島與鎖定畫面字幕", isOn: $settings.liveActivity)
                    Toggle("觸覺回饋（震動）", isOn: $settings.haptics)
                } header: {
                    Text("提醒")
                } footer: {
                    Text("鎖定螢幕或切到其他 App 時仍會繼續接收；收到廣播會推播通知，動態島與鎖定畫面會顯示最新字幕。接收中狀態列會顯示橘色的麥克風指示燈。")
                }

                Section {
                    Toggle("持續震動直到按「我知道了」", isOn: $settings.emergencyVibration)
                    Toggle("鎖定螢幕時也持續震動（實驗）", isOn: $settings.emergencyVibrationBackground)
                        .disabled(!settings.emergencyVibration)
                } header: {
                    Text("緊急廣播")
                } footer: {
                    Text("收到緊急廣播時，每 1.6 秒強烈震動一次，直到按下「我知道了」或停止接收，最多震 5 分鐘。鎖定螢幕時的震動是實驗功能，iOS 不保證每支手機都有效，無效時仍會收到通知。關閉持續震動時，只會震動一次。")
                }

                Section {
                    LabeledContent("模板庫版本", value: "v\(templates.pack.packVersion)")
                    LabeledContent("模板數", value: "\(templates.pack.templates.count)")
                    LabeledContent("來源", value: templates.source == .bundled ? String(localized: "App 內建") : String(localized: "線上更新"))
                    if let d = templates.lastChecked {
                        LabeledContent("上次檢查") { Text(d, format: .relative(presentation: .named)) }
                    }
                    Button {
                        Task { await templates.checkForUpdate() }
                    } label: {
                        HStack {
                            Text("檢查更新")
                            Spacer()
                            if templates.isChecking { ProgressView() }
                        }
                    }
                    .disabled(templates.isChecking)
                    if let r = templates.lastResult {
                        switch r {
                        case .updated(let v): Text("已更新到 v\(v)。").font(.footnote).foregroundStyle(.green)
                        case .upToDate: Text("已是最新版本。").font(.footnote).foregroundStyle(.secondary)
                        case .failed(let m): Text("檢查失敗：\(m)").font(.footnote).foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("模板庫")
                } footer: {
                    Text("廣播只傳送「模板編號＋參數」，字幕在手機上產生，所以沒有網路也能使用。模板庫有新版時，連上網路就會自動更新。")
                }

                Section {
                    LabeledContent("驗證資料有效到") {
                        if let day = templates.trust.expiresDay {
                            // 錨點以 UTC 日期計算：用 UTC 顯示最後一天（台灣時間會多到隔天早上 8 點）
                            Text(Date(timeIntervalSince1970: Double(day) * 86_400), format: utcDay)
                                .foregroundStyle(templates.trustExpired ? .red : .secondary)
                        } else {
                            Text("沒有資料").foregroundStyle(.red)
                        }
                    }
                    LabeledContent("車站數", value: "\(templates.trust.stations.count)")
                    LabeledContent("來源", value: templates.trustSource == .bundled ? String(localized: "App 內建") : String(localized: "線上更新"))
                } header: {
                    Text("廣播防偽")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("每則廣播都附有時間槽令牌，手機不用網路就能確認是車站發出的；無法驗證的一般廣播不會顯示。緊急廣播一律顯示，另以數位簽章確認來源。手機時間要與實際時間相差 90 秒以內。")
                        if templates.usesDemoKeys {
                            Text("⚠ 目前使用展示用的公開金鑰，不具真正的防偽效果。")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("關於") {
                    NavigationLink("運作原理") { AboutView() }
                    Link(destination: URL(string: "https://github.com/wei0731-95/hear-broadcast")!) {
                        Label("專案原始碼（GitHub）", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("設定")
            .task { await refreshStatus() }
        }
    }

    private func refreshStatus() async { notifStatus = await Notifier.authorizationStatus() }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section {
                Text("車站現有的廣播喇叭在播放廣播時，同時送出人耳聽不到的高頻聲波（19.5～20.35 kHz）。手機收到後解碼，即時顯示中文、English、日本語、한국어字幕，讓聽障者與外國旅客也能「看見」廣播。")
            }
            Section("特色") {
                feature("location", "聲音天生帶有位置資訊", "只有聽得到這支喇叭的人才收得到，手機依訊號品質自動判斷您在哪個月台。")
                feature("wifi.slash", "完全離線", "模板庫存在手機裡，地下車站斷網時照樣能用。")
                feature("figure.walk", "邊走邊收", "自動補償走動造成的都卜勒頻率偏移。")
                feature("exclamationmark.triangle", "緊急疏散模式", "緊急廣播會全螢幕紅色閃爍、震動，並由 VoiceOver 立即朗讀。")
                feature("lock.iphone", "背景接收", "鎖定螢幕也能繼續接收，動態島與鎖定畫面顯示最新字幕。")
            }
            Section("隱私") {
                Text("所有解碼都在手機上進行。App 不錄音、不保存任何聲音，也不會把聲音上傳到任何地方；只保存解出的廣播內容。")
            }
            Section("注意") {
                Text("本系統是官方廣播的輔助，緊急狀況仍以現場廣播與站務人員指示為準。")
            }
        }
        .navigationTitle("運作原理")
    }

    private func feature(_ icon: String, _ title: LocalizedStringKey, _ desc: LocalizedStringKey) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(desc).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
    }
}
