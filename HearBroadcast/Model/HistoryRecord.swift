// 收到的廣播（SwiftData，關掉 App 再開還看得到）。只存協定內容，字幕在顯示時依目前語言產生。

import Foundation
import HearKit
import SwiftData

@Model
final class HistoryRecord {
    var receivedAt: Date
    var stationId: Int
    var platform: Int
    var seq: Int
    var isTemplate: Bool
    var packVersion: Int
    var templateId: Int
    var p1: Int
    var p2: Int
    var text: String
    var quality: Double
    var fixed: Int
    var combined: Bool
    var emergency: Bool
    /// 是否顯示在看板上（月台篩選後）
    var shown: Bool
    /// 收件匣的 id（簽章驗證完成後用來更新狀態）
    var announcementId: String = ""
    /// 時間槽令牌是否驗證通過（協定 v3 之前的紀錄視為通過）
    var verified: Bool = true
    /// 緊急廣播的數位簽章狀態（SignatureState.rawValue；一般廣播為 nil）
    var signatureRaw: String?

    init(_ a: Announcement) {
        receivedAt = a.at
        stationId = a.msg.stationId
        platform = a.msg.platform
        seq = a.msg.seq
        switch a.msg.body {
        case let .template(pv, id, p1, p2):
            isTemplate = true
            packVersion = pv
            templateId = id
            self.p1 = p1
            self.p2 = p2
            text = ""
        case .text(let s):
            isTemplate = false
            packVersion = 0
            templateId = 0
            p1 = 0
            p2 = 0
            text = s
        }
        quality = a.meta.quality
        fixed = a.meta.fixed
        combined = a.meta.combined
        emergency = a.meta.emergency
        shown = a.shown
        announcementId = a.id
        verified = a.meta.verified
        signatureRaw = a.signature?.rawValue
    }

    var signature: SignatureState? { signatureRaw.flatMap(SignatureState.init(rawValue:)) }

    /// 要不要標示「未驗證」（與網頁版相同：簽章失敗，或令牌與簽章都沒有通過）
    var unverified: Bool { Announcement.isUnverified(verified: verified, signature: signature) }

    var message: BroadcastMessage {
        BroadcastMessage(
            stationId: stationId, platform: platform, seq: seq,
            body: isTemplate ? .template(packVersion: packVersion, templateId: templateId, p1: p1, p2: p2) : .text(text))
    }
}

/// 歷史紀錄最多保留幾則
let PERSISTED_HISTORY_LIMIT = 1000
