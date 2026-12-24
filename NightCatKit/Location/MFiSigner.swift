// SPDX-License-Identifier: GPL-3.0-only
//
//  MFiSigner.swift
//  MFi 配件认证签名器（机制逆向自 Reloc 的 RLMFiSigner + RLASN1DER）。
//
//  职责：
//  1. 解析 MFi/certificate.p7b（PKCS#7 SignedData DER）→ 取出配件证书链 leaf
//  2. 解析 MFi/identity.pk8（PKCS#8 ECPrivateKey）→ 构造 SecKey 私钥
//  3. 对 iPhone 发来的认证挑战（16 字节随机数）做 ECDSA-P256/SHA256 签名
//
//  DER 解析为手写最小实现（与 Reloc 的 RLASN1DER 同思路），
//  只依赖 Foundation + Security；签名走 SecKey（.ecdsaSignatureMessageX962SHA256）。

import Foundation
import Security
import CryptoKit

enum MFiSignerError: LocalizedError {
    case missingResource(String)
    case truncated(String)
    case unsupported(String)
    case keychain(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): return "MFi 资源缺失：\(name)"
        case .truncated(let where_): return "ASN.1 解析截断：\(where_)"
        case .unsupported(let what): return "不支持的格式：\(what)"
        case .keychain(let what): return "SecKey 构造失败：\(what)"
        }
    }
}

// MARK: - 最小 DER 读取器

struct DERReader {
    let data: Data
    var offset: Int

    init(_ data: Data) {
        self.data = data
        self.offset = 0
    }

    mutating func readByte() throws -> UInt8 {
        guard offset < data.count else { throw MFiSignerError.truncated("byte") }
        defer { offset += 1 }
        return data[data.startIndex + offset]
    }

    mutating func readData(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else { throw MFiSignerError.truncated("content \(count)B") }
        defer { offset += count }
        return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + count))
    }

    mutating func readLength() throws -> Int {
        let first = try readByte()
        if first < 0x80 { return Int(first) }
        let count = Int(first & 0x7F)
        guard count > 0, count <= 4 else { throw MFiSignerError.unsupported("DER length \(count) bytes") }
        var length = 0
        for _ in 0..<count { length = (length << 8) | Int(try readByte()) }
        return length
    }

    /// 读一个 TLV 的内容；读取器停在下一个元素。
    mutating func readElement() throws -> Data {
        _ = try readByte()              // tag
        let length = try readLength()
        return try readData(length)
    }

    mutating func expectTag(_ tag: UInt8, _ where_: String) throws {
        let got = try readByte()
        guard got == tag else { throw MFiSignerError.unsupported("\(where_): tag 0x\(String(got, radix: 16))") }
    }

    var isAtEnd: Bool { offset >= data.count }
}

// MARK: - 预摘要 Digest 包装（CryptoKit 兜底签名用）

/// 把外部给定的 32B SHA-256 摘要包装成 CryptoKit Digest，
/// 让 `signature(for digest:)` 走预哈希路径（不二次哈希）。
struct Prehashed32: Digest {
    let bytes: [UInt8]

    init() { self.bytes = [UInt8](repeating: 0, count: 32) }
    init(_ b: [UInt8]) { self.bytes = b }

    static var byteCount: Int { 32 }

    var startIndex: Int { 0 }
    var endIndex: Int { bytes.count }
    subscript(position: Int) -> UInt8 { bytes[position] }
    var description: String { bytes.map { String(format: "%02x", $0) }.joined() }

    func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try bytes.withUnsafeBytes(body)
    }
}

// MARK: - 签名器

final class MFiSigner {
    /// 发给 iPhone 的完整 certificate.p7b 原文（Reloc 的 certificateContainerData）
    private(set) var certificateContainerData: Data = Data()
    /// leaf 证书 DER（内部诊断用）
    private(set) var certificateData: Data = Data()
    private var privateKey: SecKey?
    /// CryptoKit 兜底路线（仅当 SecKey 导入失败时使用）
    private var ckKey: P256.Signing.PrivateKey?

    /// 从 App bundle 加载并解析证书与私钥。
    func loadCredentials() throws {
        guard let p7bURL = Bundle.main.url(forResource: "certificate", withExtension: "p7b"),
              let p7b = try? Data(contentsOf: p7bURL) else {
            throw MFiSignerError.missingResource("certificate.p7b")
        }
        guard let pk8URL = Bundle.main.url(forResource: "identity", withExtension: "pk8"),
              let pk8 = try? Data(contentsOf: pk8URL) else {
            throw MFiSignerError.missingResource("identity.pk8")
        }
        certificateContainerData = p7b
        certificateData = try Self.leafCertificate(fromPKCS7: p7b)
        let (ck, sk) = try Self.privateKey(fromPKCS8: pk8, certificate: certificateData)
        ckKey = ck
        privateKey = sk
        LogStore.shared.append("[mfi] 证书容器 \(certificateContainerData.count)B，leaf \(certificateData.count)B，私钥就绪")
    }

    var isReady: Bool { (privateKey != nil || ckKey != nil) && !certificateData.isEmpty }

    /// 认证挑战签名（Reloc 精确语义）：
    /// 挑战本身必须是 32 字节 SHA-256 摘要；签名算法 ECDSA P-256 + X9.62 prehashed；
    /// 输出转换为 64 字节 raw `r||s`（不是 DER）。
    func signChallenge(_ challenge: Data) throws -> Data {
        guard challenge.count == 32 else {
            throw MFiSignerError.unsupported("MFi-v3 challenge must be exactly 32 bytes (got \(challenge.count))")
        }
        if let key = privateKey {
            var error: Unmanaged<CFError>?
            guard let der = SecKeyCreateSignature(key, .ecdsaSignatureDigestX962SHA256,
                                                  challenge as CFData, &error) else {
                throw MFiSignerError.keychain(error?.takeRetainedValue().localizedDescription ?? "signing failed")
            }
            return try Self.derECDSASignatureToRawRS(der as Data)
        }
        if let ck = ckKey {
            // CryptoKit 兜底：挑战已是 32B SHA-256 摘要（Reloc 用 DigestX962）。
            // SHA256Digest 没有公开 init，用自定义 Digest 包装原始 32B，按「已摘要」签名。
            let sig = try ck.signature(for: Prehashed32([UInt8](challenge)))
            return sig.rawRepresentation
        }
        throw MFiSignerError.keychain("private key not loaded")
    }

    /// X9.62 DER ECDSA 签名（SEQUENCE { INTEGER r, INTEGER s }）→ 64 字节 raw `r||s`。
    static func derECDSASignatureToRawRS(_ der: Data) throws -> Data {
        var r = DERReader(der)
        let seq = try r.readElement()
        var s = DERReader(seq)
        let rInt = try s.readElement()
        let sInt = try s.readElement()
        guard !s.isAtEnd else { throw MFiSignerError.truncated("ECDSA signature") }
        func pad(_ v: Data) -> Data {
            var b = [UInt8](v)
            while b.count > 32 && b.first == 0 { b.removeFirst() }
            while b.count < 32 { b.insert(0, at: 0) }
            return Data(b.prefix(32))
        }
        let rr = pad(rInt)
        let ss = pad(sInt)
        return rr + ss
    }

    /// ECDSA raw r||s（各 32B）→ X9.62 DER（SEQUENCE { INTEGER r, INTEGER s }）。
    static func rawSignatureToDER(_ raw: Data) -> Data {
        func intDER(_ half: Data) -> Data {
            var b = [UInt8](half)
            var start = 0
            while start < b.count - 1 && b[start] == 0 { start += 1 }
            b = Array(b[start...])
            if let first = b.first, first >= 0x80 { b.insert(0x00, at: 0) }
            return derTLV(0x02, Data(b))
        }
        let r = intDER(raw.prefix(32))
        let s = intDER(raw.suffix(32))
        return derTLV(0x30, r + s)
    }

    // MARK: PKCS#7 → leaf 证书

    /// ContentInfo SEQ { contentType OID, content [0] EXPLICIT { SignedData SEQ {
    ///   version, digestAlgorithms SET, encapContentInfo, certs [0] { Certificate+ } ... } } }
    static func leafCertificate(fromPKCS7 der: Data) throws -> Data {
        var top = DERReader(der)
        var contentInfo = try top.readElement()
        var ci = DERReader(contentInfo)
        _ = try ci.readElement()                       // contentType OID
        try ci.expectTag(0xA0, "PKCS#7 content [0]")
        let sdLen = try ci.readLength()
        var sdReader = DERReader(try ci.readData(sdLen))
        var signedData = try sdReader.readElement()

        var sd = DERReader(signedData)
        _ = try sd.readElement()                       // version INTEGER
        _ = try sd.readElement()                       // digestAlgorithms SET
        _ = try sd.readElement()                       // encapContentInfo SEQ
        try sd.expectTag(0xA0, "PKCS#7 certificates [0]")
        let certsLen = try sd.readLength()
        var certs = DERReader(try sd.readData(certsLen))
        return try certs.readElement()                 // leaf Certificate SEQ
    }

    // MARK: PKCS#8 → SecKey 私钥

    /// 从证书里挖出 SPKI 的 65 字节非压缩公钥点（04||X||Y）。
    /// cert = leafCertificate 的输出（Certificate 内容）；tbs 是它的第一个元素。
    /// BIT STRING 藏在 tbs → SPKI SEQ 里，所以扫两层。匹配：66B、unused=0、
    /// 首字节 0x04（00 + 04||X||Y = 66）。
    static func publicKeyPoint(fromCertificate cert: Data) throws -> Data {
        // cert = leafCertificate 的输出 = Certificate SEQ 的「内容」（tbs + sigAlg + sigValue）。
        // 第一个元素就是 tbsCertificate SEQ 的内容；BIT STRING 在 tbs → SPKI SEQ 里。
        var top = DERReader(cert)
        let tbsData = try top.readElement()     // tbsCertificate SEQ 的内容
        let bytes = [UInt8](tbsData)

        func readLen(_ i: inout Int) -> Int? {
            guard i < bytes.count else { return nil }
            let first = bytes[i]; i += 1
            if first < 0x80 { return Int(first) }
            let n = Int(first & 0x7F)
            guard n > 0, n <= 4, i + n <= bytes.count else { return nil }
            var length = 0
            for _ in 0..<n { length = (length << 8) | Int(bytes[i]); i += 1 }
            return length
        }
        // 单层扫描：BIT STRING 且 66B、unused=0、点首 0x04
        func scan(_ b: [UInt8]) -> Data? {
            func readLen(_ b: [UInt8], _ i: inout Int) -> Int? {
                guard i < b.count else { return nil }
                let first = b[i]; i += 1
                if first < 0x80 { return Int(first) }
                let n = Int(first & 0x7F)
                guard n > 0, n <= 4, i + n <= b.count else { return nil }
                var length = 0
                for _ in 0..<n { length = (length << 8) | Int(b[i]); i += 1 }
                return length
            }
            var i = 0
            while i + 2 <= b.count {
                let tag = b[i]; i += 1
                guard let l = readLen(b, &i) else { return nil }
                guard i + l <= b.count else { return nil }
                if tag == 0x03, l == 66, b[i] == 0, i + 1 < b.count, b[i + 1] == 0x04 {
                    return Data(b[(i + 1)..<(i + 66)])
                }
                i += l
            }
            return nil
        }
        // 第一层：tbs 顶层
        if let p = scan(bytes) { return p }
        // 第二层：tbs 各顶层 SEQ（SPKI SEQ 里的 BIT STRING）
        var i = 0
        while i + 2 <= bytes.count {
            let tag = bytes[i]; i += 1
            guard let l = readLen(&i) else { break }
            guard i + l <= bytes.count else { break }
            if tag == 0x30, let p = scan(Array(bytes[i..<(i + l)])) { return p }
            i += l
        }
        throw MFiSignerError.unsupported("证书里找不到 SPKI 公钥点")
    }

    static func privateKey(fromPKCS8 der: Data, certificate: Data? = nil) throws -> (P256.Signing.PrivateKey?, SecKey?) {
        var top = DERReader(der)
        var privateKeyInfo = try top.readElement()
        var p8 = DERReader(privateKeyInfo)
        _ = try p8.readElement()                       // version INTEGER
        _ = try p8.readElement()                       // AlgorithmIdentifier SEQ
        try p8.expectTag(0x04, "PKCS#8 privateKey OCTET STRING")
        let ecLen = try p8.readLength()
        var ec = DERReader(try p8.readData(ecLen))
        var ecSeq = try ec.readElement()

        var s = DERReader(ecSeq)
        _ = try s.readElement()                        // version INTEGER
        try s.expectTag(0x04, "EC privateKey OCTET STRING")
        let scalar = try s.readData(try s.readLength())
        guard scalar.count == 32 else { throw MFiSignerError.unsupported("EC scalar \(scalar.count)B") }

        // [1] EXPLICIT publicKey：BIT STRING { 00, 04||X||Y }。
        // Reloc 的 identity.pk8 内层没带公钥 → 从 leaf 证书的 SPKI 拿。
        var publicKey = Data()
        if !s.isAtEnd {
            try s.expectTag(0xA1, "EC publicKey [1]")
            let bitLen = try s.readLength()
            var bit = DERReader(try s.readData(bitLen))
            try bit.expectTag(0x03, "EC publicKey BIT STRING")
            let pointLen = try bit.readLength()
            var point = try bit.readData(pointLen)
            if let first = point.first, first == 0 { point = point.dropFirst() }
            publicKey = point
        }
        if !(publicKey.count == 65 && publicKey.first == 0x04) {
            guard let certificate, !certificate.isEmpty else {
                throw MFiSignerError.unsupported("EC public key \(publicKey.count)B，且无证书可兜底")
            }
            publicKey = try publicKeyPoint(fromCertificate: certificate)
        }
        // SEC1 uncompressed private key: 04 || scalar(32) || X(32) || Y(32)（SecKey X9.63 顺序）
        let sec1 = Data([0x04]) + scalar + Data(publicKey.dropFirst())

        // Reloc 精确路线优先：SecKeyCreateWithData(04||X||Y||d) + ECSECPrimeRandom/Private/256，
        // 与 Reloc 的 RLMFiSigner 完全一致（iOS 27 同为公开 API，Reloc 即用此格式成功导入）。
        // RFC5915 SEC1 DER：ECPrivateKey { version=1, privateKey, [1] publicKey }
        let sec1DER = Self.rfc5915DER(scalar: scalar, publicKey: publicKey)
        let relocX963 = Data(publicKey) + scalar
        let attempts: [(String, Data, [CFString: Any])] = [
            ("Reloc 04||X||Y||K", relocX963, [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits: 256,
            ]),
            ("X9.63(04||d||X||Y)", sec1, [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            ]),
            ("X9.63+keySize256", sec1, [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits: 256,
            ]),
            ("PKCS#8 DER", der, [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            ]),
            ("RFC5915 SEC1 DER", sec1DER, [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            ]),
        ]
        var lastError = "unknown"
        for (name, data, attrs) in attempts {
            var err: Unmanaged<CFError>?
            if let key = SecKeyCreateWithData(data as CFData, attrs as CFDictionary, &err) {
                LogStore.shared.append("[mfi] SecKey 构造成功（格式 \(name)，\(data.count)B）")
                return (nil, key)
            }
            lastError = err?.takeRetainedValue().localizedDescription ?? "unknown"
            LogStore.shared.append("[mfi] SecKey 格式 \(name)（\(data.count)B）失败：\(lastError)")
        }
        LogStore.shared.append("[mfi] SecKey 全部失败，试 CryptoKit 兜底…")

        // 兜底路线：CryptoKit（corecrypto 纯软件实现，不走 Security framework 导入限制）。
        // CryptoKit x963Representation（private key）= 04||X||Y||K（公钥在前，private key 在尾），
        // 与 SecKeyCreateWithData 的 04||K||X||Y 顺序相反！两种顺序都试。
        let ckX963 = Data(publicKey) + scalar
        do {
            let ck = try P256.Signing.PrivateKey(x963Representation: ckX963)
            LogStore.shared.append("[mfi] CryptoKit 私钥导入成功（x963 04||X||Y||K，\(ckX963.count)B）")
            return (ck, nil)
        } catch {
            LogStore.shared.append("[mfi] CryptoKit 04||X||Y||K 失败：\(error.localizedDescription)")
        }
        do {
            let ck = try P256.Signing.PrivateKey(x963Representation: sec1)
            LogStore.shared.append("[mfi] CryptoKit 私钥导入成功（x963 04||K||X||Y）")
            return (ck, nil)
        } catch {
            LogStore.shared.append("[mfi] CryptoKit 04||K||X||Y 也失败：\(error.localizedDescription)")
        }
        throw MFiSignerError.keychain("所有 EC 私钥格式均被拒（最后一个：\(lastError)）")
    }

    /// 最小 DER TLV 编码。
    private static func derTLV(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        let n = content.count
        if n < 0x80 {
            out.append(UInt8(n))
        } else if n < 0x100 {
            out.append(contentsOf: [0x81, UInt8(n)])
        } else {
            out.append(contentsOf: [0x82, UInt8(n >> 8), UInt8(n & 0xFF)])
        }
        out.append(content)
        return out
    }

    /// RFC5915：ECPrivateKey SEQ { version=1, privateKey OCTET STRING, [1] publicKey BIT STRING }。
    private static func rfc5915DER(scalar: Data, publicKey: Data) -> Data {
        var inner = Data()
        inner += derTLV(0x02, Data([0x01]))                                  // version 1
        inner += derTLV(0x04, scalar)                                        // privateKey
        inner += derTLV(0xA1, derTLV(0x03, Data([0x00]) + publicKey))        // [1] BIT STRING
        return derTLV(0x30, inner)
    }
}
