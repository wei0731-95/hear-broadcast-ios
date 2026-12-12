// 進階設定與工程數據：接收頻段、月台判斷方式、同步分數、成功／失敗次數。

import HearKit
import SwiftUI

struct AdvancedSheet: View {
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(TemplateStore.self) private var templates
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Picker("接收頻段", selection: $settings.band) {
                        Text("自動偵測").tag(-1)
                        ForEach(CANDIDATES.indices, id: \.self) { i in
                            Text(verbatim: bandLabel(CANDIDATES[i])).tag(i)
                        }
                    }
                    .disabled(receiver.isRunning)
                } footer: {
                    Text(receiver.isRunning
                        ? "接收中無法更改頻段，請先停止接收。"
                        : "自動偵測會同時掃描 4 個頻段 × 2 種速度，收到第一則後鎖定。")
                }

                Section("月台判斷方式") {
                    Picker("月台", selection: platformBinding) {
                        Text("自動").tag(0)
                        ForEach(1...max(1, platformCount), id: \.self) { p in
                            Text(verbatim: platformLabel(p)).tag(p)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                if receiver.isPassengerRunning {
                    Section("工程數據") {
                        LabeledContent("同步分數", value: (receiver.level?.score ?? 0).formatted(.number.precision(.fractionLength(2))))
                        LabeledContent("頻偏", value: "\(Int((receiver.level?.offsetHz ?? 0).rounded())) Hz")
                        LabeledContent("成功／失敗", value: "\(receiver.level?.stats.ok ?? 0)／\(receiver.level?.stats.fail ?? 0)")
                        LabeledContent("重送合併", value: "\(receiver.level?.stats.combined ?? 0)")
                        LabeledContent("取樣率", value: "\(Int(receiver.sampleRate)) Hz")
                    }
                }

                Section {
                    Button("清除本次接收紀錄", role: .destructive) { receiver.clearSession() }
                } footer: {
                    Text("換車站時可以清除，讓手機重新鎖定車站與月台。")
                }
            }
            .navigationTitle("進階設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var platformCount: Int { templates.station(receiver.stationId)?.platforms ?? 2 }

    private var platformBinding: Binding<Int> {
        Binding(
            get: { settings.platformMode == .auto ? 0 : settings.manualPlatform },
            set: { v in receiver.setPlatformMode(v == 0 ? .auto : .manual, manual: v == 0 ? settings.manualPlatform : v) })
    }
}
