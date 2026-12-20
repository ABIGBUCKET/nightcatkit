// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors
// 派生自 GestaltX（GPL-3.0）的 CustomizationFiles.swift，仅保留提示音功能
// 实际用到的子集：CustomizationFailure、SHA-256 摘要、写后校验保存。
import Foundation
import CryptoKit

struct CustomizationFailure: LocalizedError {
    let key: String
    init(_ key: String) { self.key = key }
    var errorDescription: String? { L(key) }
}

enum CustomizationFiles {
    static let maximumFile = 256 * 1024 * 1024
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func saveVerified<T: Codable>(_ object: T, to url: URL) throws {
        let data = try PropertyListEncoder().encode(object)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == data else { throw CustomizationFailure("The original files could not be backed up.") }
    }
}
