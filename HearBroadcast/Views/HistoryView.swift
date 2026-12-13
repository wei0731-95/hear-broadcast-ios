// 歷史紀錄：存在手機裡（SwiftData），依日期分組，字幕依目前選的語言重新產生。

import HearKit
import SwiftData
import SwiftUI

struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates
    @Query(sort: \HistoryRecord.receivedAt, order: .reverse) private var records: [HistoryRecord]
    @State private var confirmClear = false
    @State private var onlyShown = false

    private var filtered: [HistoryRecord] { onlyShown ? records.filter(\.shown) : records }

    private var groups: [(day: Date, items: [HistoryRecord])] {
        let cal = Calendar.current
        let dict = Dictionary(grouping: filtered) { cal.startOfDay(for: $0.receivedAt) }
        return dict.keys.sorted(by: >).map { ($0, dict[$0]!) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        "還沒有收到廣播", systemImage: "tray",
                        description: Text("在「接收」頁按「開始接收」，收到的車站廣播會自動保存在這裡。"))
                } else {
                    List {
                        ForEach(groups, id: \.day) { g in
                            Section {
                                ForEach(g.items) { r in
                                    AnnouncementRow(
                                        msg: r.message, at: r.receivedAt, emergency: r.emergency, shown: r.shown,
                                        translation: translate(r), unverified: r.unverified)
                                }
                                .onDelete { idx in
                                    for i in idx { context.delete(g.items[i]) }
                                    try? context.save()
                                }
                            } header: {
                                Text(g.day, format: .dateTime.year().month().day().weekday())
                            }
                        }
                    }
                }
            }
            .navigationTitle("紀錄")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Toggle("只顯示看板上的廣播", isOn: $onlyShown)
                    } label: {
                        Label("篩選", systemImage: onlyShown ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    LanguageMenu()
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label("全部清除", systemImage: "trash")
                    }
                    .disabled(records.isEmpty)
                }
            }
            .confirmationDialog("要清除全部 \(records.count) 則紀錄嗎？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("全部清除", role: .destructive) {
                    try? context.delete(model: HistoryRecord.self)
                    try? context.save()
                }
            } message: {
                Text("清除後無法復原。")
            }
        }
    }

    private func translate(_ r: HistoryRecord) -> Translation {
        let tr = PackTranslator(pack: templates.pack, station: templates.station(r.stationId))
        return tr.translate(r.message, settings.lang)
            ?? Translation(text: String(localized: "未知的模板 #\(r.templateId)（模板庫可能需要更新）"), needsReview: false, original: true)
    }
}
