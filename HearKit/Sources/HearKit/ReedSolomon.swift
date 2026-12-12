// Reed-Solomon 錯誤更正碼（GF(256)、本原多項式 0x11d、fcr = 0、generator α = 2）。
// 移植自網頁版 src/modem/rs.ts：Berlekamp-Massey、Chien search、Forney，含抹除解碼，
// 修正後重新計算 syndrome 驗證，避免「修成錯的」。修正能力：2 × 錯誤數 + 抹除數 ≤ nsym。

import Foundation

private let GF: (exp: [Int], log: [Int]) = {
    var exp = [Int](repeating: 0, count: 512)
    var log = [Int](repeating: 0, count: 256)
    var x = 1
    for i in 0..<255 {
        exp[i] = x
        log[x] = i
        x <<= 1
        if x & 0x100 != 0 { x ^= 0x11d }
    }
    for i in 255..<512 { exp[i] = exp[i - 255] }
    return (exp, log)
}()

@inline(__always) private func mod255(_ a: Int) -> Int { ((a % 255) + 255) % 255 }

/// GF(256) 乘法
@inline(__always) public func gfMul(_ x: Int, _ y: Int) -> Int {
    (x == 0 || y == 0) ? 0 : GF.exp[GF.log[x] + GF.log[y]]
}
/// GF(256) 除法（y ≠ 0）
@inline(__always) public func gfDiv(_ x: Int, _ y: Int) -> Int {
    precondition(y != 0, "GF 除以 0")
    return x == 0 ? 0 : GF.exp[mod255(GF.log[x] + 255 - GF.log[y])]
}
/// GF(256) 次方（x ≠ 0，p 可為負數）
@inline(__always) public func gfPow(_ x: Int, _ p: Int) -> Int { GF.exp[mod255(GF.log[x] * p)] }
/// GF(256) 乘法反元素
@inline(__always) public func gfInv(_ x: Int) -> Int { GF.exp[255 - GF.log[x]] }

private typealias Poly = [Int]

private func polyScale(_ p: Poly, _ x: Int) -> Poly { p.map { gfMul($0, x) } }

private func polyAdd(_ p: Poly, _ q: Poly) -> Poly {
    let n = max(p.count, q.count)
    var r = Poly(repeating: 0, count: n)
    for i in 0..<p.count { r[i + n - p.count] = p[i] }
    for i in 0..<q.count { r[i + n - q.count] ^= q[i] }
    return r
}

private func polyMul(_ p: Poly, _ q: Poly) -> Poly {
    var r = Poly(repeating: 0, count: p.count + q.count - 1)
    for j in 0..<q.count { for i in 0..<p.count { r[i + j] ^= gfMul(p[i], q[j]) } }
    return r
}

/// 以 Horner 法求多項式在 x 的值（係數由高次到低次）
private func polyEval(_ p: Poly, _ x: Int) -> Int {
    var y = p[0]
    for i in p.indices.dropFirst() { y = gfMul(y, x) ^ p[i] }
    return y
}

private func polyDiv(_ a: Poly, _ b: Poly) -> (Poly, Poly) {
    var o = a
    let steps = a.count - (b.count - 1)
    if steps > 0 {
        for i in 0..<steps {
            let c = o[i]
            if c != 0 { for j in 1..<b.count where b[j] != 0 { o[i + j] ^= gfMul(b[j], c) } }
        }
    }
    let s = o.count - (b.count - 1)
    return (Array(o[0..<s]), Array(o[s...]))
}

private var genCache: [Int: [Int]] = [:]
private let genLock = NSLock()

/// 生成多項式 g(x) = Π (x − α^i)，i = 0..nsym−1
public func generatorPoly(_ nsym: Int) -> [Int] {
    genLock.lock()
    defer { genLock.unlock() }
    if let hit = genCache[nsym] { return hit }
    var g: Poly = [1]
    for i in 0..<nsym { g = polyMul(g, [1, gfPow(2, i)]) }
    genCache[nsym] = g
    return g
}

/// RS 編碼：回傳「原訊息 + nsym 個檢查位元組」
public func rsEncode(_ msg: [Int], nsym: Int) -> [Int] {
    precondition(msg.count + nsym <= 255, "訊息太長")
    let g = generatorPoly(nsym)
    var out = msg + [Int](repeating: 0, count: nsym)
    for i in 0..<msg.count {
        let c = out[i]
        if c != 0 { for j in 1..<g.count { out[i + j] ^= gfMul(g[j], c) } }
    }
    for i in 0..<msg.count { out[i] = msg[i] }
    return out
}

/// 計算 syndrome（第 0 項固定補 0，與參考實作的索引一致）
private func syndromes(_ msg: Poly, _ nsym: Int) -> Poly {
    var s: Poly = [0]
    for i in 0..<nsym { s.append(polyEval(msg, gfPow(2, i))) }
    return s
}

private func errataLocator(_ coefPos: [Int]) -> Poly {
    var e: Poly = [1]
    for i in coefPos { e = polyMul(e, polyAdd([1], [gfPow(2, i), 0])) }
    return e
}

private func errorEvaluator(_ s: Poly, _ errLoc: Poly, _ n: Int) -> Poly {
    polyDiv(polyMul(s, errLoc), [1] + [Int](repeating: 0, count: n + 1)).1
}

private struct ForneyFailure: Error {}

/// Forney 演算法：已知所有錯誤（含抹除）的位置，算出數值並修正
private func correctErrata(_ msg: Poly, _ synd: Poly, _ pos: [Int]) throws -> Poly {
    let coefPos = pos.map { msg.count - 1 - $0 }
    let errLoc = errataLocator(coefPos)
    let errEval = Array(errorEvaluator(Array(synd.reversed()), errLoc, errLoc.count - 1).reversed())
    let X = coefPos.map { gfPow(2, $0) }
    var E = Poly(repeating: 0, count: msg.count)
    let evalRev = Array(errEval.reversed())
    for i in 0..<X.count {
        let Xi = X[i]
        let XiInv = gfInv(Xi)
        var locPrime = 1
        for j in 0..<X.count where j != i { locPrime = gfMul(locPrime, 1 ^ gfMul(XiInv, X[j])) }
        if locPrime == 0 { throw ForneyFailure() }
        let y = gfMul(Xi, polyEval(evalRev, XiInv))
        E[pos[i]] = gfDiv(y, locPrime)
    }
    return polyAdd(msg, E)
}

private func forneySyndromes(_ synd: Poly, _ erasePos: [Int], _ nmess: Int) -> Poly {
    var fsynd = Array(synd.dropFirst())
    for p in erasePos {
        let x = gfPow(2, nmess - 1 - p)
        if fsynd.count > 1 {
            for j in 0..<(fsynd.count - 1) { fsynd[j] = gfMul(fsynd[j], x) ^ fsynd[j + 1] }
        }
    }
    return fsynd
}

/// Berlekamp-Massey
private func errorLocator(_ synd: Poly, _ iterations: Int) -> Poly {
    var errLoc: Poly = [1]
    var oldLoc: Poly = [1]
    for i in 0..<max(0, iterations) {
        let K = i
        var delta = synd[K]
        var j = 1
        while j < errLoc.count && K - j >= 0 {
            delta ^= gfMul(errLoc[errLoc.count - 1 - j], synd[K - j])
            j += 1
        }
        oldLoc.append(0)
        if delta != 0 {
            if oldLoc.count > errLoc.count {
                let newLoc = polyScale(oldLoc, delta)
                oldLoc = polyScale(errLoc, gfInv(delta))
                errLoc = newLoc
            }
            errLoc = polyAdd(errLoc, polyScale(oldLoc, delta))
        }
    }
    while let f = errLoc.first, f == 0 { errLoc.removeFirst() }
    return errLoc
}

/// Chien search：找到的根數必須等於多項式次數
private func findErrors(_ errLocRev: Poly, _ nmess: Int) -> [Int]? {
    let errs = errLocRev.count - 1
    var pos: [Int] = []
    for i in 0..<nmess where polyEval(errLocRev, gfPow(2, i)) == 0 { pos.append(nmess - 1 - i) }
    return pos.count == errs ? pos : nil
}

public struct RsDecodeResult: Sendable {
    /// 修正後的原訊息（不含檢查位元組）
    public let data: [Int]
    /// 實際被改動的位元組數
    public let fixed: Int
    /// 解碼時找到的未知錯誤數
    public let errors: Int
    /// 使用的抹除數
    public let erasures: Int
}

/// 解碼失敗
public struct RsError: Error, CustomStringConvertible {
    public let description: String
}

/// RS 解碼（支援抹除）。
/// - Parameters:
///   - erasures: 抹除位置（碼字索引，0 起算）
///   - reserve: 保留的偵錯餘量：要求 2e + f ≤ nsym − reserve
public func rsDecode(_ codeword: [Int], nsym: Int, erasures erasePos: [Int] = [], reserve: Int = 0) throws -> RsDecodeResult {
    let received = codeword
    var msg = received
    if erasePos.count > nsym - reserve { throw RsError(description: "抹除數太多") }
    for p in erasePos { msg[p] = 0 }
    var synd = syndromes(msg, nsym)
    var errPos: [Int] = []
    if synd.contains(where: { $0 != 0 }) {
        let fsynd = forneySyndromes(synd, erasePos, msg.count)
        let errLoc = errorLocator(fsynd, nsym - erasePos.count)
        let errs = errLoc.count - 1
        if 2 * errs + erasePos.count > nsym - reserve { throw RsError(description: "錯誤太多，超過更正能力") }
        if errs > 0 {
            guard let found = findErrors(Array(errLoc.reversed()), msg.count) else {
                throw RsError(description: "無法定位錯誤")
            }
            errPos = found
        }
        let all = erasePos + errPos
        if !all.isEmpty {
            let out: Poly
            do { out = try correctErrata(msg, synd, all) } catch { throw RsError(description: "Forney 失敗") }
            synd = syndromes(out, nsym)
            if synd.contains(where: { $0 != 0 }) { throw RsError(description: "修正後驗證失敗") }
            for i in 0..<out.count { msg[i] = out[i] }
        } else {
            throw RsError(description: "syndrome 不為 0 但找不到錯誤")
        }
    }
    var fixed = 0
    for i in 0..<msg.count where msg[i] != received[i] { fixed += 1 }
    return RsDecodeResult(
        data: Array(msg[0..<(msg.count - nsym)]), fixed: fixed, errors: errPos.count, erasures: erasePos.count)
}
