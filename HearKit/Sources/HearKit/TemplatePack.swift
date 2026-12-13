// 模板庫與站點資料（對應網頁版 src/data/schema.ts、render.ts、services/index.ts 的 PackTranslator）。

import Foundation

/// 支援的字幕語言
public enum Lang: String, CaseIterable, Codable, Identifiable, Sendable {
    case zh, en, ja, ko, nan, hak

    public var id: String { rawValue }

    /// 選單顯示名稱（各語言的自稱）
    public var label: String {
        switch self {
        case .zh: "中文"
        case .en: "English"
        case .ja: "日本語"
        case .ko: "한국어"
        case .nan: "台語"
        case .hak: "客語"
        }
    }

    /// BCP 47 標籤（VoiceOver 朗讀用）
    public var tag: String {
        switch self {
        case .zh: "zh-TW"
        case .en: "en"
        case .ja: "ja"
        case .ko: "ko"
        case .nan: "nan-TW"
        case .hak: "hak-TW"
        }
    }

    /// App 提供選擇的字幕語言（模板庫仍保有台語、客語資料，只是不開放選擇）
    public static let captionLanguages: [Lang] = [.zh, .en, .ja, .ko]

    /// 依系統偏好語言選出預設字幕語言
    public static func preferred(_ languages: [String] = Locale.preferredLanguages) -> Lang {
        for l in languages {
            let code = l.lowercased().split(separator: "-").first.map(String.init) ?? ""
            if let v = Lang(rawValue: code), captionLanguages.contains(v) { return v }
        }
        // 與網頁版相同：不支援的手機語言預設英文
        return .en
    }
}

/// 六種語言的文字
public struct Localized: Codable, Hashable, Sendable {
    public var zh, en, ja, ko, nan, hak: String

    public subscript(_ l: Lang) -> String {
        switch l {
        case .zh: zh
        case .en: en
        case .ja: ja
        case .ko: ko
        case .nan: nan
        case .hak: hak
        }
    }
}

public struct LangFlags: Codable, Hashable, Sendable {
    public var zh, en, ja, ko, nan, hak: Bool

    public subscript(_ l: Lang) -> Bool {
        switch l {
        case .zh: zh
        case .en: en
        case .ja: ja
        case .ko: ko
        case .nan: nan
        case .hak: hak
        }
    }
}

/// 模板參數：p1、p2 各一個位元組
public struct TemplateParam: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case number, station, exit, platform }
    public var key: String
    public var type: Kind
    public var label: String
    public var min: Int?
    public var max: Int?
}

public struct BroadcastTemplate: Codable, Hashable, Identifiable, Sendable {
    public enum Category: String, Codable, Sendable { case general, emergency }
    public var id: Int
    public var name: String
    public var category: Category
    public var params: [TemplateParam]
    public var text: Localized
    public var needsReview: LangFlags
}

public struct TemplatePack: Codable, Hashable, Sendable {
    public var packVersion: Int
    public var templates: [BroadcastTemplate]

    public func template(_ id: Int) -> BroadcastTemplate? { templates.first { $0.id == id } }
}

public struct NamedItem: Codable, Hashable, Sendable {
    public var id: Int
    public var name: Localized
}

public struct Station: Codable, Hashable, Sendable {
    public var stationId: Int
    public var name: Localized
    public var platforms: Int
    public var exits: [NamedItem]
    public var destinations: [NamedItem]
}

public struct StationsFile: Codable, Hashable, Sendable {
    public var stations: [Station]

    public func station(_ id: Int?) -> Station? {
        guard let id else { return nil }
        return stations.first { $0.stationId == id }
    }
}

/// 資料格式錯誤
public struct DataFormatError: Error, CustomStringConvertible {
    public let description: String
}

extension TemplatePack {
    /// 解析並驗證 template-pack.json
    public static func decode(_ data: Data) throws -> TemplatePack {
        let p: TemplatePack
        do { p = try JSONDecoder().decode(TemplatePack.self, from: data) } catch {
            throw DataFormatError(description: "template-pack.json 格式錯誤：\(error.localizedDescription)")
        }
        guard (0...255).contains(p.packVersion) else {
            throw DataFormatError(description: "template-pack.json：packVersion 超出範圍")
        }
        for t in p.templates where !(0...255).contains(t.id) || t.params.count > 2 {
            throw DataFormatError(description: "template-pack.json：模板 #\(t.id) 格式錯誤")
        }
        return p
    }
}

extension StationsFile {
    /// 解析並驗證 stations.json
    public static func decode(_ data: Data) throws -> StationsFile {
        let s: StationsFile
        do { s = try JSONDecoder().decode(StationsFile.self, from: data) } catch {
            throw DataFormatError(description: "stations.json 格式錯誤：\(error.localizedDescription)")
        }
        guard !s.stations.isEmpty else { throw DataFormatError(description: "stations.json：至少要有一個車站") }
        for st in s.stations where !(1...15).contains(st.platforms) {
            throw DataFormatError(description: "stations.json：車站 #\(st.stationId) 月台數錯誤")
        }
        return s
    }
}

// MARK: - 模板渲染

/// 參數值在指定語言下的顯示文字
public func paramText(_ t: BroadcastTemplate, key: String, value: Int, station: Station?, lang: Lang) -> String {
    guard let def = t.params.first(where: { $0.key == key }) else { return String(value) }
    switch def.type {
    case .station:
        if let d = station?.destinations.first(where: { $0.id == value }) { return d.name[lang] }
        return "#\(value)"
    case .exit:
        if let e = station?.exits.first(where: { $0.id == value }) { return e.name[lang] }
        return "\(value)"
    case .platform, .number:
        return String(value)
    }
}

/// 字幕的一段文字；`emphasized` 為參數（目的地、分鐘數、月台、出口），畫面上要突顯
public struct TextPart: Hashable, Sendable {
    public let text: String
    public let emphasized: Bool

    public init(_ text: String, emphasized: Bool = false) {
        self.text = text
        self.emphasized = emphasized
    }
}

/// 產生某語言的字幕文字：替換 {p1}、{p2}、{station}
public func renderTemplate(_ t: BroadcastTemplate, p1: Int, p2: Int, station: Station?, lang: Lang) -> String {
    renderTemplateParts(t, p1: p1, p2: p2, station: station, lang: lang).map(\.text).joined()
}

/// 同 renderTemplate，但把參數切成獨立的段落，方便畫面突顯重點資訊
public func renderTemplateParts(_ t: BroadcastTemplate, p1: Int, p2: Int, station: Station?, lang: Lang) -> [TextPart] {
    let src = t.text[lang]
    var parts: [TextPart] = []
    var plain = ""
    func flush() {
        if !plain.isEmpty { parts.append(TextPart(plain)) }
        plain = ""
    }
    var i = src.startIndex
    while i < src.endIndex {
        if src[i] == "{", let close = src[i...].firstIndex(of: "}") {
            let name = String(src[src.index(after: i)..<close])
            let isWord = !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            if isWord {
                switch name {
                case "p1", "p2":
                    flush()
                    let text = paramText(t, key: name, value: name == "p1" ? p1 : p2, station: station, lang: lang)
                    if !text.isEmpty { parts.append(TextPart(text, emphasized: true)) }
                case "station": plain += station?.name[lang] ?? ""
                default: plain += src[i...close]
                }
                i = src.index(after: close)
                continue
            }
        }
        plain.append(src[i])
        i = src.index(after: i)
    }
    flush()
    return parts
}

/// 一則字幕的譯文
public struct Translation: Hashable, Sendable {
    public let text: String
    /// 這個語言的譯文是否待校對
    public let needsReview: Bool
    /// 是否為原文
    public let original: Bool
    /// 分段文字（參數段要突顯）；接起來等於 text
    public let parts: [TextPart]

    public init(text: String, needsReview: Bool, original: Bool, parts: [TextPart]? = nil) {
        self.text = text
        self.needsReview = needsReview
        self.original = original
        self.parts = parts ?? [TextPart(text)]
    }
}

/// 模板庫查表翻譯；自由文字直接顯示原文
public struct PackTranslator {
    public let pack: TemplatePack
    public let station: Station?

    public init(pack: TemplatePack, station: Station?) {
        self.pack = pack
        self.station = station
    }

    public func translate(_ msg: BroadcastMessage, _ lang: Lang) -> Translation? {
        switch msg.body {
        case .text(let s):
            return Translation(text: s, needsReview: false, original: true)
        case let .template(_, id, p1, p2):
            guard let t = pack.template(id) else { return nil }
            let parts = renderTemplateParts(t, p1: p1, p2: p2, station: station, lang: lang)
            return Translation(
                text: parts.map(\.text).joined(),
                needsReview: t.needsReview[lang], original: lang == .zh, parts: parts)
        }
    }

    /// 是否為緊急類模板
    public func isEmergency(_ msg: BroadcastMessage) -> Bool {
        guard let id = msg.templateId else { return false }
        return pack.template(id)?.category == .emergency
    }
}
