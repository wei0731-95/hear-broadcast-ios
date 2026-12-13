// 乘客端的收訊流程（不含畫面）：協定 v3 解碼 → 時間槽令牌驗證 → 收件匣 → 緊急廣播簽章收集與驗證。
// 對應網頁版 src/features/rx/RxPage.tsx 的 onEvent／checkSignature；App 與測試共用同一份邏輯。

import Foundation

public final class PassengerReceiver {
    public let inbox = Inbox()
    public private(set) var trust: TrustStore
    private var verifier: TokenVerifier
    private let signatures = SignatureCollector()
    /// 因為無法驗證來源而隱藏的一般廣播數
    public private(set) var hiddenUnverified = 0

    public enum Outcome {
        case message(ReceiveResult)
        /// 簽章片段；簽章收齊、驗證後有更新到某則緊急廣播時 updated = true
        case signature(updated: Bool)
    }

    public init(trust: TrustStore) {
        self.trust = trust
        verifier = TokenVerifier(trust: trust)
    }

    /// 換新的信任資料（線上更新後）
    public func setTrust(_ t: TrustStore) {
        trust = t
        verifier = TokenVerifier(trust: t)
    }

    /// 處理一個解碼成功（通過 RS）的封包
    /// - Parameter isEmergency: 這則訊息是不是緊急類模板（依模板庫判斷）
    /// - Throws: ProtocolError 不是合法的協定 v3 封包
    public func receive(
        payload: [UInt8], quality: Double, fixed: Int, combined: Bool, now: Date,
        isEmergency: (BroadcastMessage) -> Bool
    ) throws -> Outcome {
        switch try decodePacket(payload) {
        case .signature(let part):
            guard let done = signatures.addPart(part, now: now) else { return .signature(updated: false) }
            return .signature(updated: check(part.stationId, done))
        case .message(let msg):
            let emergency = isEmergency(msg)
            let verified = verifier.verify(stationId: msg.stationId, token: msg.token, now: now).ok
            let meta = ReceiveMeta(quality: quality, fixed: fixed, combined: combined, emergency: emergency, verified: verified)
            var r = inbox.receive(msg, meta: meta, now: now)
            if r.status == .new && !verified && !emergency { hiddenUnverified += 1 }
            if emergency, let done = signatures.addMessage(stationId: msg.stationId, seq: msg.seq, message: payload, now: now) {
                _ = check(msg.stationId, done)
                // 簽章比訊息先收齊（漏收第一次的訊息）：回傳更新後的狀態
                if let a = r.announcement, let updated = inbox.history.first(where: { $0.id == a.id }) {
                    r = ReceiveResult(status: r.status, announcement: updated, switchedFrom: r.switchedFrom)
                }
            }
            return .message(r)
        }
    }

    /// 簽章收齊後驗證，更新對應緊急廣播的狀態
    private func check(_ stationId: Int, _ done: SignatureCollector.Complete) -> Bool {
        let state: SignatureState
        if let key = trust.publicKey(stationId: stationId) {
            switch verifySignature(publicKey: key, message: done.message, signature: done.signature) {
            case .verified: state = .verified
            case .failed: state = .failed
            case .unsupported: state = .unavailable
            }
        } else {
            state = .unavailable
        }
        return inbox.setSignature(state) { a in
            a.msg.stationId == stationId && (try? encodeMessage(a.msg)) == done.message
        }
    }

    /// 重新開始（換站或使用者清除）
    public func reset() {
        inbox.reset()
        hiddenUnverified = 0
    }
}
