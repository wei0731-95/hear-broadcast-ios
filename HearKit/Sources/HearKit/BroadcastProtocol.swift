// 協定 v3：封包 payload 格式（對應網頁版 src/modem/protocol.ts；v2 加上防偽）。
// v3 與 v2 互不相容：版本不同的封包一律拒收。
//
// 廣播訊息（模板、自由文字）：
// | 位元組 | 欄位 |
// |---|---|
// | 0 | (version << 4) | type；version = 3；type 1 = 模板、2 = 自由文字、3 = 簽章片段 |
// | 1 | stationId（0～255） |
// | 2 | platform（0 = 全站，含緊急廣播；1～15 = 月台） |
// | 3 | seq（0～255 循環，用於去重） |
// | 模板 4～7 | packVersion、templateId、p1、p2 |
// | 文字 4～ | UTF-8 文字，最多 36 bytes |
// | 最後 8 bytes | 時間槽令牌（Auth.swift；全為 0 = 沒有令牌） |
//
// 簽章片段（緊急廣播的 Ed25519 簽章 64 bytes 拆成兩包）：
// | 0 | (3 << 4) | 3 |
// | 1 | stationId |
// | 2 | 被簽署訊息的 seq |
// | 3 | 片段編號（0、1） |
// | 4～35 | 簽章的 32 bytes |

import Foundation

public let PROTOCOL_VERSION = 3
public let TYPE_TEMPLATE = 1
public let TYPE_TEXT = 2
public let TYPE_SIGNATURE = 3
public let HEADER_BYTES = 4
/// 時間槽令牌長度
public let TOKEN_BYTES = 8
/// 模板封包長度（含令牌）
public let TEMPLATE_BYTES = 8 + TOKEN_BYTES
/// 自由文字最多幾個位元組
public let MAX_TEXT_BYTES = DEFAULTS.maxLen - HEADER_BYTES - TOKEN_BYTES
/// 簽章片段：資料長度、片段數
public let SIGNATURE_PART_BYTES = 32
public let SIGNATURE_PARTS = 2
public let MAX_PLATFORM = 15
/// 沒有令牌
public let NO_TOKEN = [UInt8](repeating: 0, count: TOKEN_BYTES)

/// 協定 v3 廣播訊息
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
    /// 時間槽令牌（8 bytes）；全為 0 = 沒有令牌（乘客端視為未驗證）
    public var token: [UInt8]

    public init(stationId: Int, platform: Int, seq: Int, body: Body, token: [UInt8] = NO_TOKEN) {
        self.stationId = stationId
        self.platform = platform
        self.seq = seq
        self.body = body
        self.token = token
    }

    public var templateId: Int? {
        if case .template(_, let id, _, _) = body { return id }
        return nil
    }
}

/// 緊急廣播簽章的一個片段
public struct SignaturePart: Hashable, Sendable {
    public var stationId: Int
    /// 被簽署訊息的 seq
    public var seq: Int
    public var part: Int
    public var data: [UInt8]

    public init(stationId: Int, seq: Int, part: Int, data: [UInt8]) {
        self.stationId = stationId
        self.seq = seq
        self.part = part
        self.data = data
    }
}

/// 解碼後的任一種封包
public enum Packet: Hashable, Sendable {
    case message(BroadcastMessage)
    case signature(SignaturePart)
}

/// 協定格式錯誤
public struct ProtocolError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

private func u8(_ v: Int, _ name: String, _ maxV: Int = 255) throws -> UInt8 {
    guard v >= 0 && v <= maxV else { throw ProtocolError(description: "\(name) 必須是 0～\(maxV) 的整數") }
    return UInt8(v)
}

/// 編碼訊息為 payload 位元組（令牌放在最後 8 bytes）
public func encodeMessage(_ m: BroadcastMessage) throws -> [UInt8] {
    guard m.token.count == TOKEN_BYTES else { throw ProtocolError(description: "令牌必須是 \(TOKEN_BYTES) bytes") }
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
        return head + [try u8(pv, "packVersion"), try u8(id, "templateId"), try u8(p1, "p1"), try u8(p2, "p2")] + m.token
    case .text(let s):
        let text = Array(s.utf8)
        if text.isEmpty { throw ProtocolError(description: "文字不可為空") }
        if text.count > MAX_TEXT_BYTES {
            throw ProtocolError(description: "文字最多 \(MAX_TEXT_BYTES) bytes（目前 \(text.count)）")
        }
        return head + text + m.token
    }
}

/// 編碼簽章片段
public func encodeSignaturePart(_ s: SignaturePart) throws -> [UInt8] {
    guard s.data.count == SIGNATURE_PART_BYTES else {
        throw ProtocolError(description: "簽章片段必須是 \(SIGNATURE_PART_BYTES) bytes")
    }
    return [
        UInt8((PROTOCOL_VERSION << 4) | TYPE_SIGNATURE),
        try u8(s.stationId, "stationId"),
        try u8(s.seq, "seq"),
        try u8(s.part, "part", SIGNATURE_PARTS - 1),
    ] + s.data
}

/// 解碼任一種封包。版本、型別、長度、UTF-8 都會驗證，可作為 RS 之外的額外完整性檢查。
/// 這裡只檢查格式；令牌與簽章的驗證在 Auth.swift。
public func decodePacket(_ p: [UInt8]) throws -> Packet {
    if p.count < HEADER_BYTES + 1 { throw ProtocolError(description: "封包太短") }
    let version = Int(p[0] >> 4)
    let type = Int(p[0] & 15)
    if version != PROTOCOL_VERSION { throw ProtocolError(description: "不支援的協定版本 \(version)") }
    if type == TYPE_SIGNATURE {
        if p.count != HEADER_BYTES + SIGNATURE_PART_BYTES { throw ProtocolError(description: "簽章片段長度不符") }
        if Int(p[3]) >= SIGNATURE_PARTS { throw ProtocolError(description: "簽章片段編號 \(p[3]) 超出範圍") }
        return .signature(.init(stationId: Int(p[1]), seq: Int(p[2]), part: Int(p[3]), data: Array(p[HEADER_BYTES...])))
    }
    let platform = Int(p[2])
    if platform > MAX_PLATFORM { throw ProtocolError(description: "月台編號 \(platform) 超出範圍") }
    let stationId = Int(p[1])
    let seq = Int(p[3])
    if type == TYPE_TEMPLATE {
        if p.count != TEMPLATE_BYTES { throw ProtocolError(description: "模板封包長度必須是 \(TEMPLATE_BYTES)") }
        return .message(BroadcastMessage(
            stationId: stationId, platform: platform, seq: seq,
            body: .template(packVersion: Int(p[4]), templateId: Int(p[5]), p1: Int(p[6]), p2: Int(p[7])),
            token: Array(p[(p.count - TOKEN_BYTES)...])))
    }
    if type == TYPE_TEXT {
        if p.count < HEADER_BYTES + 1 + TOKEN_BYTES { throw ProtocolError(description: "文字封包太短") }
        var bytes = Array(p[HEADER_BYTES..<(p.count - TOKEN_BYTES)])
        // 與瀏覽器 TextDecoder 相同：去掉開頭的 BOM
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw ProtocolError(description: "文字不是合法的 UTF-8")
        }
        return .message(BroadcastMessage(
            stationId: stationId, platform: platform, seq: seq, body: .text(text),
            token: Array(p[(p.count - TOKEN_BYTES)...])))
    }
    throw ProtocolError(description: "未知的封包型別 \(type)")
}

/// 解碼廣播訊息（模板或自由文字）；簽章片段會丟出錯誤
public func decodeMessage(_ p: [UInt8]) throws -> BroadcastMessage {
    switch try decodePacket(p) {
    case .message(let m): return m
    case .signature: throw ProtocolError(description: "這是簽章片段，不是廣播訊息")
    }
}

/// packVersion 是否比本機的新（序號循環比較：差距 1～127 視為較新）
public func isNewerPack(_ remote: Int, _ local: Int) -> Bool {
    let d = (remote - local) & 0xff
    return d >= 1 && d <= 127
}
