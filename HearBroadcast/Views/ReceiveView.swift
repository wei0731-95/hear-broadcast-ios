// 乘客主畫面：一鍵開始接收 → 最新廣播看板（最上面、最大）、一行接收狀態、較早的廣播。

import HearKit
import SwiftUI

struct ReceiveView: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates
    @State private var showAdvanced = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 接收中：狀態縮成一行，最新廣播放最上面
                    if receiver.isPassengerRunning {
                        StatusBar()
                        notices
                        SubtitleBoard()
                    } else {
                        if receiver.latest != nil { SubtitleBoard() }
                        StartCard()
                        notices
                    }
                    if !earlier.isEmpty { earlierList }
                }
                .padding()
                .animation(.smooth, value: receiver.flashToken)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("聽見廣播")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    LanguageMenu()
                    FontSizeMenu()
                    Button { showAdvanced = true } label: {
                        Label("進階設定", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showAdvanced) { AdvancedSheet() }
        }
    }

    @ViewBuilder private var notices: some View {
        if receiver.packOutdated {
            Notice(
                text: templates.isChecking ? "正在下載新版模板庫…" : "模板庫需要更新：請連上網路，到「設定」檢查更新。",
                systemImage: "arrow.down.circle")
        }
        switch receiver.stationNotice {
        case .other(let id):
            Notice(text: "收到其他車站（\(stationName(id))）的訊號，已忽略。", systemImage: "exclamationmark.triangle") {
                Button("改收這個車站") { receiver.switchStation(to: id) }
            }
        case .switched(let id):
            Notice(text: "已改收「\(stationName(id))」的廣播。", systemImage: "arrow.triangle.swap") {
                Button("知道了") { receiver.dismissStationNotice() }
            }
        case nil:
            EmptyView()
        }
        if receiver.hiddenUnverified > 0 {
            Notice(
                text: "已隱藏 \(receiver.hiddenUnverified) 則無法驗證來源的廣播（可能是偽造的，或手機時間不正確）。",
                systemImage: "exclamationmark.shield")
        }
        if templates.trustExpired {
            Notice(text: "防偽資料已過期，無法驗證廣播來源：請連上網路，到「設定」檢查更新。", systemImage: "exclamationmark.shield")
        }
        if receiver.interrupted {
            Notice(text: "收音被系統中斷（例如來電），結束後會自動恢復。", systemImage: "pause.circle")
        }
    }

    private func stationName(_ id: Int) -> String {
        templates.station(id)?.name[settings.lang] ?? "#\(id)"
    }

    /// 看板以外、較早收到的廣播
    private var earlier: [Announcement] {
        Array(receiver.session.filter { $0.id != receiver.latest?.id }.prefix(20))
    }

    private var earlierList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("較早的廣播")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(earlier) { a in
                    AnnouncementRow(
                        msg: a.msg, at: a.at, emergency: a.meta.emergency, shown: a.shown,
                        translation: receiver.render(a.msg, settings.lang), unverified: a.unverified, dimmed: true)
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    if a.id != earlier.last?.id { Divider().padding(.leading) }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
        }
        .transition(.opacity)
    }
}

// MARK: - 開始卡片

private struct StartCard: View {
    @Environment(ReceiverService.self) private var receiver

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "ear.and.waveform")
                .font(.system(size: 52, weight: .medium))
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, isActive: receiver.isStarting)
            Text("按下後允許使用麥克風，手機收到車站廣播的高頻訊號就會顯示字幕。不用網路，鎖定螢幕也能繼續接收。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await receiver.start(.passenger) }
            } label: {
                Text(receiver.isStarting ? "正在開啟麥克風…" : "開始接收")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(receiver.isStarting)
            if case .diagnostics = receiver.purpose {
                Text("硬體診斷正在使用麥克風；開始接收會先停止診斷。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let err = receiver.errorMessage {
                VStack(spacing: 8) {
                    Label(err, systemImage: "mic.slash")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    if err == MicError.denied.errorDescription {
                        Button("打開設定") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .font(.footnote)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
    }
}

// MARK: - 接收狀態（一行，點一下展開）

private struct StatusBar: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .symbolEffect(.variableColor.iterative, isActive: !receiver.interrupted)
                            .foregroundStyle(.green)
                        Text(receiver.isDemo ? "示範模式" : "接收中")
                            .fontWeight(.semibold)
                        Text(summary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(expanded ? "收合接收細節" : "展開接收細節"))
                Button(role: .destructive) { receiver.stop() } label: { Text("停止") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if expanded {
                VStack(spacing: 8) {
                    Divider().padding(.vertical, 4)
                    LabeledContent("月台") { Text(receiver.statusLine) }
                    LabeledContent("車站") { Text(stationName) }
                    LabeledContent("頻段") {
                        Text(receiver.locked.map { String(localized: "已鎖定 \(bandLabel($0))") } ?? String(localized: "掃描中"))
                            .foregroundStyle(receiver.locked?.isLowBand == true ? .orange : .secondary)
                    }
                }
                .padding(.top, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }

    /// 一行摘要：「第 1 月台・示範站」
    private var summary: String {
        var parts: [String] = []
        if let p = receiver.currentPlatform { parts.append(platformLabel(p)) }
        if let s = templates.station(receiver.stationId) {
            parts.append(s.name[settings.lang])
        } else if let id = receiver.stationId {
            parts.append("#\(id)")
        }
        if parts.isEmpty { return receiver.locked == nil ? String(localized: "搜尋訊號中") : String(localized: "等待廣播") }
        return parts.joined(separator: "・")
    }

    private var stationName: String {
        if let s = templates.station(receiver.stationId) { return s.name[settings.lang] }
        if let id = receiver.stationId { return "#\(id)" }
        return String(localized: "尚未收到")
    }
}

// MARK: - 字幕看板

/// 品牌藍（與 App 圖示、AccentColor 一致）
let brandBlue = Color(red: 0.12, green: 0.30, blue: 0.60)

/// 新廣播「NEW」標籤顯示的秒數
private let FRESH_SECONDS: TimeInterval = 30

struct SubtitleBoard: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var textFont: Font {
        switch settings.fontSize {
        case 1: .title2.weight(.semibold)
        case 3: .largeTitle.weight(.bold)
        default: .title.weight(.bold)
        }
    }

    var body: some View {
        // 動畫閉包不在主執行緒上，先把值取出來
        let reduceMotion = reduceMotion
        let tint = tint
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            card(now: ctx.date)
        }
        .keyframeAnimator(initialValue: Pulse(), trigger: receiver.flashToken) { content, v in
            content
                .scaleEffect(reduceMotion ? 1 : v.scale)
                .overlay {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(tint.opacity(v.flash))
                        .allowsHitTesting(false)
                }
        } keyframes: { _ in
            // 放大彈一下＋閃三次；減少動態效果時只柔和地亮一次
            KeyframeTrack(\.scale) {
                SpringKeyframe(1.03, duration: 0.18)
                SpringKeyframe(1.0, duration: 0.5, spring: .bouncy)
            }
            KeyframeTrack(\.flash) {
                if reduceMotion {
                    LinearKeyframe(0.15, duration: 0.3)
                    LinearKeyframe(0, duration: 0.9)
                } else {
                    LinearKeyframe(0.2, duration: 0.1)
                    LinearKeyframe(0, duration: 0.25)
                    LinearKeyframe(0.2, duration: 0.1)
                    LinearKeyframe(0, duration: 0.25)
                    LinearKeyframe(0.2, duration: 0.1)
                    LinearKeyframe(0, duration: 0.6)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("字幕看板"))
        .accessibilityValue(Text(receiver.latest.map { receiver.render($0.msg, settings.lang).text } ?? ""))
    }

    private struct Pulse {
        var scale = 1.0
        var flash = 0.0
    }

    private var isEmergency: Bool { receiver.latest?.meta.emergency == true }
    private var tint: Color { isEmergency ? .red : brandBlue }

    private func card(now: Date) -> some View {
        let fresh = receiver.latest.map { now.timeIntervalSince($0.at) < FRESH_SECONDS } ?? false
        return VStack(alignment: .leading, spacing: 14) {
            header(now: now, fresh: fresh)
            if let a = receiver.latest {
                let tr = receiver.render(a.msg, settings.lang)
                VStack(alignment: .leading, spacing: 12) {
                    Text(caption(tr))
                        .font(textFont)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.locale, Locale(identifier: settings.lang.tag))
                    if a.meta.emergency { AuthLine(announcement: a) }
                    Text(metaLine(a, tr))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .id(a.id)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            } else {
                Text("等待廣播中")
                    .font(textFont)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .background(
            isEmergency ? Color.red.opacity(0.08) : Color(.secondarySystemGroupedBackground),
            in: .rect(cornerRadius: 20))
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
        .overlay {
            // 新廣播外框亮起，30 秒後淡掉
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(tint.opacity(fresh || isEmergency ? 0.9 : 0), lineWidth: 2)
                .animation(.easeOut(duration: 0.8), value: fresh)
        }
        .clipShape(.rect(cornerRadius: 20))
    }

    @ViewBuilder private func header(now: Date, fresh: Bool) -> some View {
        HStack(spacing: 8) {
            if let a = receiver.latest {
                PlatformBadge(platform: a.msg.platform, emergency: a.meta.emergency)
                Text(a.meta.emergency ? String(localized: "緊急廣播") : platformLabel(a.msg.platform))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(a.meta.emergency ? .red : .primary)
                if fresh {
                    Text("NEW")
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(.white)
                        .background(tint, in: .capsule)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel(Text("新廣播"))
                }
                Spacer(minLength: 0)
                Text(relativeTime(a.at, now: now))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(fresh ? tint : .secondary)
                    .contentTransition(.numericText())
            } else {
                Image(systemName: "text.bubble")
                    .foregroundStyle(.secondary)
                Text("最新廣播")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .animation(.snappy, value: fresh)
    }

    /// 參數（目的地、分鐘數、月台、出口）用品牌色粗體加淡底色標出
    private func caption(_ tr: Translation) -> AttributedString {
        var out = AttributedString()
        for p in tr.parts {
            var piece = AttributedString(p.text)
            if p.emphasized {
                piece.foregroundColor = tint
                piece.backgroundColor = tint.opacity(0.12)
                piece.font = textFont.weight(.heavy)
            }
            out += piece
        }
        return out
    }

    private func metaLine(_ a: Announcement, _ tr: Translation) -> String {
        var parts = [a.at.formatted(date: .omitted, time: .shortened)]
        parts.append(a.meta.fixed > 0 ? String(localized: "自動修正 \(a.meta.fixed) 個錯誤") : String(localized: "無錯誤"))
        if a.meta.combined { parts.append(String(localized: "重送合併")) }
        if tr.needsReview { parts.append(String(localized: "翻譯待校對")) }
        return parts.joined(separator: "・")
    }
}

/// 「剛剛」「3 分鐘前」；超過一小時顯示時刻
func relativeTime(_ at: Date, now: Date) -> String {
    let s = max(0, now.timeIntervalSince(at))
    if s < 60 { return String(localized: "剛剛") }
    if s < 3600 { return String(localized: "\(Int(s / 60)) 分鐘前") }
    return at.formatted(date: .omitted, time: .shortened)
}

struct PlatformBadge: View {
    let platform: Int
    var emergency = false

    var body: some View {
        Group {
            if emergency {
                Image(systemName: "exclamationmark.triangle.fill")
            } else if platform == 0 {
                Text("全站").font(.caption.bold())
            } else {
                Text(verbatim: "\(platform)").font(.headline.monospacedDigit())
            }
        }
        .frame(minWidth: 30, minHeight: 30)
        .padding(.horizontal, platform == 0 && !emergency ? 6 : 0)
        .foregroundStyle(emergency ? .white : brandBlue)
        .background(emergency ? Color.red : Color.yellow, in: .capsule)
        .accessibilityLabel(Text(emergency ? String(localized: "緊急廣播") : platformLabel(platform)))
    }
}

// MARK: - 共用元件

struct AnnouncementRow: View {
    let msg: BroadcastMessage
    let at: Date
    let emergency: Bool
    let shown: Bool
    let translation: Translation
    /// 標示「未驗證」（令牌與簽章都沒有通過，或簽章驗證失敗）
    var unverified = false
    var showDate = false
    /// 接收頁「較早的廣播」：字小一點、顏色淡一點，讓看板更突出
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if emergency {
                    Text("緊急")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .foregroundStyle(.white)
                        .background(.red, in: .capsule)
                }
                if unverified {
                    Text("未驗證")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .foregroundStyle(.orange)
                        .overlay(Capsule().strokeBorder(.orange))
                }
                Text(translation.text)
                    .font(dimmed ? .subheadline : .body)
                    .foregroundStyle(shown && !dimmed ? .primary : .secondary)
            }
            HStack(spacing: 4) {
                Text(at, format: showDate ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute().second())
                Text("・\(platformLabel(msg.platform))")
                if !shown { Text(unverified ? "・未顯示" : "・其他月台（未顯示）") }
                if translation.needsReview { Text("・翻譯待校對") }
            }
            .font(.caption)
            .foregroundStyle(dimmed ? .tertiary : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct Notice<Action: View>: View {
    let text: LocalizedStringKey
    let systemImage: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(text, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .font(.footnote)
        .padding(12)
        .background(Color.orange.opacity(0.15), in: .rect(cornerRadius: 12))
    }
}

extension Notice where Action == EmptyView {
    init(text: LocalizedStringKey, systemImage: String) {
        self.init(text: text, systemImage: systemImage) { EmptyView() }
    }
}

// MARK: - 防偽驗證狀態

/// 緊急廣播的驗證狀態說明（與網頁版相同）；ok = 是否為可放心的狀態，full = 數位簽章已驗證
struct AuthStatus {
    let text: String
    let ok: Bool
    let full: Bool

    init(_ a: Announcement) {
        switch a.signature {
        case .verified:
            (text, ok, full) = (String(localized: "已驗證：數位簽章正確，確定是車站發出的廣播"), true, true)
        case .failed:
            (text, ok, full) = (String(localized: "驗證失敗：可能是偽造的廣播。請以現場廣播與站務人員指示為準。"), false, false)
        case .pending:
            (text, ok, full) = a.meta.verified
                ? (String(localized: "來源已初步確認，數位簽章驗證中…"), true, false)
                : (String(localized: "尚未驗證來源，數位簽章驗證中…"), false, false)
        case .unavailable, .missing, nil:
            if a.meta.verified {
                (text, ok, full) = (String(localized: "來源已初步確認（沒有收到數位簽章）"), true, false)
            } else if a.signature == .unavailable {
                (text, ok, full) = (String(localized: "這支手機無法驗證數位簽章。請以現場廣播與站務人員指示為準。"), false, false)
            } else {
                (text, ok, full) = (String(localized: "無法確認來源（沒有收到數位簽章）。請以現場廣播與站務人員指示為準。"), false, false)
            }
        }
    }

    var systemImage: String {
        full ? "checkmark.shield.fill" : ok ? "shield.lefthalf.filled" : "exclamationmark.shield.fill"
    }
}

/// 看板上緊急廣播的驗證狀態
struct AuthLine: View {
    let announcement: Announcement

    var body: some View {
        let s = AuthStatus(announcement)
        Label(s.text, systemImage: s.systemImage)
            .font(.footnote.weight(s.ok ? .regular : .semibold))
            .foregroundStyle(s.full ? Color.green : s.ok ? Color.secondary : Color.red)
            .contentTransition(.opacity)
            .animation(.default, value: s.text)
    }
}

struct LanguageMenu: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker("字幕語言", selection: $settings.lang) {
                ForEach(Lang.captionLanguages) { l in Text(verbatim: l.label).tag(l) }
            }
        } label: {
            Label("字幕語言", systemImage: "globe")
        }
    }
}

struct FontSizeMenu: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker("字級", selection: $settings.fontSize) {
                Text("小").tag(1)
                Text("中").tag(2)
                Text("大").tag(3)
            }
        } label: {
            Label("字級", systemImage: "textformat.size")
        }
    }
}
