// 協定 v2：封包 payload 格式（對應網頁版 src/modem/protocol.ts）。
//
// | 位元組 | 欄位 |
// |---|---|
// | 0 | (version << 4) | type；version = 2；type 1 = 模板、2 = 自由文字 |
// | 1 | stationId（0～255） |
// | 2 | platform（0 = 全站，含緊急廣播；1～15 = 月台） |
// | 3 | seq（0～255 循環，用於去重） |
// | 模板 4～7 | packVersion、templateId、p1、p2 |
// | 文字 4～ | UTF-8 文字，最多 44 bytes |

import Foundation

public let PROTOCOL_VERSION = 2
public let TYPE_TEMPLATE = 1
public let TYPE_TEXT = 2
public let HEADER_BYTES = 4
public let TEMPLATE_BYTES = 8
public let MAX_TEXT_BYTES = DEFAULTS.maxLen - HEADER_BYTES
public let MAX_PLATFORM = 15

/// 協定 v2 訊息
public struct BroadcastMessage: Hashable, Codable, Sendable {
    public enum Body: Hashable, Codable, Sendable {
        case template(packVersion: Int, templateId: Int, p1: Int, p2: Int)
        case text(String)
    }

    public var stationId: Int
    /// 0 = 全站
    public var platform: Int
    public var seq: Int
    public var body: Body

    public init(stationId: Int, platform: Int, seq: Int, body: Body) {
        self.stationId = stationId
        self.platform = platform
        self.seq = seq
        self.body = body
    }

    public var templateId: Int? {
        if case .template(_, let id, _, _) = body { return id }
        return nil
    }
}

/// 協定格式錯誤
public struct ProtocolError: Error, CustomStringConvertible {
    public let description: String
}

private func u8(_ v: Int, _ name: String, _ maxV: Int = 255) throws -> UInt8 {
    guard v >= 0 && v <= maxV else { throw ProtocolError(description: "\(name) 必須是 0～\(maxV) 的整數") }
    return UInt8(v)
}

/// 編碼訊息為 payload 位元組
public func encodeMessage(_ m: BroadcastMessage) throws -> [UInt8] {
    let isTemplate: Bool
    if case .template = m.body { isTemplate = true } else { isTemplate = false }
    let head: [UInt8] = [
        UInt8((PROTOCOL_VERSION << 4) | (isTemplate ? TYPE_TEMPLATE : TYPE_TEXT)),
        try u8(m.stationId, "stationId"),
        try u8(m.platform, "platform", MAX_PLATFORM),
        try u8(m.seq, "seq"),
    ]
    switch m.body {
    case let .template(pv, id, p1, p2):
        return head + [try u8(pv, "packVersion"), try u8(id, "templateId"), try u8(p1, "p1"), try u8(p2, "p2")]
    case .text(let s):
        let text = Array(s.utf8)
        if text.isEmpty { throw ProtocolError(description: "文字不可為空") }
        if text.count > MAX_TEXT_BYTES {
            throw ProtocolError(description: "文字最多 \(MAX_TEXT_BYTES) bytes（目前 \(text.count)）")
        }
        return head + text
    }
}

/// 解碼 payload。版本、型別、長度、UTF-8 都會驗證，可作為 RS 之外的額外完整性檢查。
public func decodeMessage(_ p: [UInt8]) throws -> BroadcastMessage {
    if p.count < HEADER_BYTES + 1 { throw ProtocolError(description: "封包太短") }
    let version = Int(p[0] >> 4)
    let type = Int(p[0] & 15)
    if version != PROTOCOL_VERSION { throw ProtocolError(description: "不支援的協定版本 \(version)") }
    let platform = Int(p[2])
    if platform > MAX_PLATFORM { throw ProtocolError(description: "月台編號 \(platform) 超出範圍") }
    let stationId = Int(p[1])
    let seq = Int(p[3])
    if type == TYPE_TEMPLATE {
        if p.count != TEMPLATE_BYTES { throw ProtocolError(description: "模板封包長度必須是 8") }
        return BroadcastMessage(
            stationId: stationId, platform: platform, seq: seq,
            body: .template(packVersion: Int(p[4]), templateId: Int(p[5]), p1: Int(p[6]), p2: Int(p[7])))
    }
    if type == TYPE_TEXT {
        var bytes = Array(p[HEADER_BYTES...])
        // 與瀏覽器 TextDecoder 相同：去掉開頭的 BOM
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw ProtocolError(description: "文字不是合法的 UTF-8")
        }
        return BroadcastMessage(stationId: stationId, platform: platform, seq: seq, body: .text(text))
    }
    throw ProtocolError(description: "未知的封包型別 \(type)")
}

/// packVersion 是否比本機的新（序號循環比較：差距 1～127 視為較新）
public func isNewerPack(_ remote: Int, _ local: Int) -> Bool {
    let d = (remote - local) & 0xff
    return d >= 1 && d <= 127
}
