// 乘客主畫面：一鍵開始接收 → 字幕看板、月台判斷、本次接收紀錄。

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
                    if receiver.isPassengerRunning {
                        StatusCard()
                    } else {
                        StartCard()
                    }
                    notices
                    SubtitleBoard()
                    if !receiver.session.isEmpty { sessionList }
                }
                .padding()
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
        if let other = receiver.otherStation {
            Notice(text: "收到其他車站（#\(other)）的訊號，已忽略。", systemImage: "exclamationmark.triangle")
        }
        if receiver.interrupted {
            Notice(text: "收音被系統中斷（例如來電），結束後會自動恢復。", systemImage: "pause.circle")
        }
    }

    private var sessionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本次接收")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(receiver.session.prefix(20)) { a in
                    AnnouncementRow(
                        msg: a.msg, at: a.at, emergency: a.meta.emergency, shown: a.shown,
                        translation: receiver.render(a.msg, settings.lang))
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    if a.id != receiver.session.prefix(20).last?.id { Divider().padding(.leading) }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
        }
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

// MARK: - 接收狀態

private struct StatusCard: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    Text(receiver.isDemo ? "示範模式" : "正在接收月台廣播").font(.headline)
                } icon: {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: !receiver.interrupted)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button(role: .destructive) { receiver.stop() } label: { Text("停止") }
                    .buttonStyle(.bordered)
            }
            Divider()
            LabeledContent("月台") {
                Text(receiver.statusLine).bold()
            }
            LabeledContent("車站") {
                Text(stationName).bold()
            }
            LabeledContent("頻段") {
                Text(receiver.locked.map { String(localized: "已鎖定 \(bandLabel($0))") } ?? String(localized: "掃描中"))
                    .bold()
                    .foregroundStyle(receiver.locked?.isLowBand == true ? .orange : .primary)
            }
        }
        .font(.subheadline)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }

    private var stationName: String {
        if let s = templates.station(receiver.stationId) { return s.name[settings.lang] }
        if let id = receiver.stationId { return "#\(id)" }
        return String(localized: "尚未收到")
    }
}

// MARK: - 字幕看板

struct SubtitleBoard: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @State private var highlight = false

    private var textFont: Font {
        switch settings.fontSize {
        case 1: .title2.weight(.semibold)
        case 3: .largeTitle.weight(.bold)
        default: .title.weight(.bold)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let a = receiver.latest {
                    PlatformBadge(platform: a.msg.platform, emergency: a.meta.emergency)
                    Text(a.msg.platform == 0 ? "最新廣播" : "月台・最新廣播")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(a.at, format: .dateTime.hour().minute())
                        .font(.subheadline.monospacedDigit())
                } else {
                    Text("最新廣播").font(.subheadline.weight(.semibold))
                    Spacer()
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(boardHeader)

            VStack(alignment: .leading, spacing: 10) {
                if let a = receiver.latest {
                    let tr = receiver.render(a.msg, settings.lang)
                    Text(tr.text)
                        .font(textFont)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.locale, Locale(identifier: settings.lang.tag))
                    Text(metaLine(a, tr))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("等待廣播中")
                        .font(textFont)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(minHeight: 140, alignment: .topLeading)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(Color.yellow.opacity(highlight ? 0.25 : 0).allowsHitTesting(false))
        .clipShape(.rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("字幕看板"))
        .accessibilityValue(Text(receiver.latest.map { receiver.render($0.msg, settings.lang).text } ?? ""))
        .onChange(of: receiver.flashToken) {
            highlight = true
            withAnimation(.easeOut(duration: 1.2)) { highlight = false }
        }
    }

    private var boardHeader: Color {
        receiver.latest?.meta.emergency == true ? .red : Color(red: 0.12, green: 0.30, blue: 0.60)
    }

    private func metaLine(_ a: Announcement, _ tr: Translation) -> String {
        var parts = [platformLabel(a.msg.platform)]
        parts.append(a.meta.fixed > 0 ? String(localized: "自動修正 \(a.meta.fixed) 個錯誤") : String(localized: "無錯誤"))
        if a.meta.combined { parts.append(String(localized: "重送合併")) }
        if tr.needsReview { parts.append(String(localized: "翻譯待校對")) }
        return parts.joined(separator: "・")
    }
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
        .foregroundStyle(emergency ? .white : Color(red: 0.12, green: 0.30, blue: 0.60))
        .background(emergency ? Color.red.opacity(0.6) : Color.yellow, in: .capsule)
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
    var showDate = false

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
                Text(translation.text)
                    .font(.body)
                    .foregroundStyle(shown ? .primary : .secondary)
            }
            HStack(spacing: 4) {
                Text(at, format: showDate ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute().second())
                Text("・\(platformLabel(msg.platform))")
                if !shown { Text("・其他月台（未顯示）") }
                if translation.needsReview { Text("・翻譯待校對") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct Notice: View {
    let text: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.orange.opacity(0.15), in: .rect(cornerRadius: 12))
    }
}

struct LanguageMenu: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker("字幕語言", selection: $settings.lang) {
                ForEach(Lang.allCases) { l in Text(verbatim: l.label).tag(l) }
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
