// 緊急疏散畫面：全螢幕紅色閃爍、震動、VoiceOver 立即朗讀，按「我知道了」才關閉。

import HearKit
import SwiftUI

struct EmergencyView: View {
    let announcement: Announcement
    let dismiss: () -> Void
    @Environment(ReceiverService.self) private var receiver
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = true

    var body: some View {
        // 簽章驗證完成後狀態會更新：顯示收件匣裡最新的版本
        let current = receiver.emergency?.id == announcement.id ? receiver.emergency! : announcement
        let tr = receiver.render(current.msg, settings.lang)
        let auth = AuthStatus(current)
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 80))
            Text("緊急廣播")
                .font(.system(size: 44, weight: .heavy))
            Text(tr.text)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.locale, Locale(identifier: settings.lang.tag))
            Text(announcement.at, format: .dateTime.hour().minute().second())
                .font(.headline.monospacedDigit())
                .opacity(0.85)
            // 驗證狀態：放在內容之後，朗讀時先唸內容
            Label(auth.text, systemImage: auth.systemImage)
                .font(.callout.weight(auth.ok ? .regular : .bold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(auth.ok ? 0.16 : 0.28), in: .rect(cornerRadius: 12))
                .animation(.default, value: auth.text)
            Spacer()
            Button(action: dismiss) {
                Text("我知道了")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(.red)
            .controlSize(.large)
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((bright ? Color.red : Color(red: 0.55, green: 0, blue: 0)).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            // 「減少動態效果」開啟時不閃爍
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) { bright = false }
        }
        .interactiveDismissDisabled()
    }
}
