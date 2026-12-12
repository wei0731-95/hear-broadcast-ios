// App 與 Live Activity 小工具共用的資料格式。

import ActivityKit
import Foundation

struct BroadcastActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 最新一則字幕（尚未收到時為空字串）
        var text: String
        /// 「第 1 月台」「全站」等已在地化的標籤
        var platformLabel: String
        /// 月台號碼（0 = 全站；nil = 尚未收到）
        var platform: Int?
        /// 收到時間
        var receivedAt: Date?
        /// 是否為緊急廣播
        var emergency: Bool
        /// 狀態列文字（例如「目前判斷您在第 1 月台」）
        var status: String
    }

    /// 開始接收的時間
    var startedAt: Date
}
