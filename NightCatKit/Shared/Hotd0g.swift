// SPDX-License-Identifier: GPL-3.0-only
//
//  Hotd0g.swift
//  NightCatKit
//
//  Swift wrapper over the hotd0g shim (Hotd0gShim.{h,m}), ported from Facet's
//  Sources/Core/Hotd0g.swift. hotd0g by Simon Münch (lostfnm):
//  https://github.com/lostfnm/hotd0g
//
//  The shim reconnects after an interrupted/invalidated XPC connection and
//  writes files in place with open(O_WRONLY|O_TRUNC) instead of Foundation's
//  atomic temp-file + rename, which the granted sandbox extension does not
//  always cover. NightCatKit's SpringBoard / Media / app-container access
//  goes through it (worse_query alone cannot mint tokens for /var/mobile
//  paths on iOS 27.2 — containermanagerd's token mint returns nil there).

import Foundation
import Darwin

enum Hotd0gError: LocalizedError {
    case xpc(String)
    case access(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .xpc(let s):
            let lower = s.lowercased()
            if Hotd0g.bundleMismatch()
                || lower.contains("interrupted")
                || lower.contains("invalidated")
                || lower.contains("4097")
                || lower.contains("could not create") {
                return "签名 / Bundle ID 不匹配：系统助手拒绝了 XPC 连接。请让 App 的 Bundle ID 与证书 App ID 一致，或用 SideStore / AltStore / LiveContainer / 通配证书安装。"
            }
            return "无法连接助手服务：" + s
        case .access(let s): return "无法获得访问权：" + s
        case .io(let s): return "读/写失败：" + s
        }
    }
}

enum Hotd0g {
    // MARK: - Dictionary helpers

    private static func dict(_ value: Any?) -> [String: Any] {
        if let d = value as? [String: Any] { return d }
        if let d = value as? NSDictionary {
            var out: [String: Any] = [:]
            for (k, v) in d { if let k = k as? String { out[k] = v } }
            return out
        }
        return [:]
    }

    private static func check(_ result: [String: Any]) throws {
        if result["ok"] as? Bool == true { return }
        let stage = result["stage"] as? String ?? "?"
        let detail = result["detail"] as? String ?? "unknown"
        switch stage {
        case "connect", "interrupted", "timeout": throw Hotd0gError.xpc(detail)
        case "open", "read", "write": throw Hotd0gError.io(detail)
        default: throw Hotd0gError.access(detail)
        }
    }

    // MARK: - External sandbox tokens (blobswap compatibility, kept minimal)

    private static let tokenLock = NSLock()
    private static var consumedRoots: Set<String> = []

    static var activeTokenPaths: [String] {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return consumedRoots.sorted()
    }

    private static func normalizePath(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p.hasPrefix("/var/") { p = "/private" + p }
        return p
    }

    static func hasTokenCoverage(for path: String) -> Bool {
        if isUnsandboxed { return true }
        let target = normalizePath(path)
        tokenLock.lock()
        let roots = consumedRoots
        tokenLock.unlock()
        for root in roots {
            if target == root || target.hasPrefix(root + "/") {
                return true
            }
        }
        return false
    }

    // MARK: - Connection

    @discardableResult
    static func connect() -> Bool {
        if !activeTokenPaths.isEmpty { return true }
        let ok = dict(hd_connect())["ok"] as? Bool == true
        LogStore.shared.append("[hotd0g] XPC 连接：\(ok ? "OK" : "失败")")
        return ok
    }

    /// True when the binary carries the TrollStore no-sandbox entitlement, so
    /// every system path is reachable with a plain syscall and hotd0g's XPC
    /// grant dance is unnecessary.
    static let isUnsandboxed: Bool = {
        let fd = open("/private/var/mobile", O_RDONLY | O_DIRECTORY)
        if fd >= 0 { close(fd); return true }
        return false
    }()

    static func grant(_ path: String) throws {
        if isUnsandboxed { return }
        if hasTokenCoverage(for: path) { return }
        let result = dict(hd_grant_path(path))
        let ok = result["ok"] as? Bool == true
        LogStore.shared.append("[hotd0g] grant \(normalizePath(path))：\(ok ? "OK" : "失败（\(result["detail"] as? String ?? "?")）")")
        try check(result)
        if let granted = result["path"] as? String, !granted.isEmpty {
            tokenLock.lock()
            consumedRoots.insert(normalizePath(granted))
            tokenLock.unlock()
        }
    }

    /// PhotosFileProvider traversal route — needed for
    /// `/private/var/mobile/Container*` and `/private/var/mobile/Media`.
    static func grantPhotos(_ path: String) throws {
        if isUnsandboxed { return }
        if hasTokenCoverage(for: path) { return }
        let result = dict(hd_photos_grant(path))
        let ok = result["ok"] as? Bool == true
        LogStore.shared.append("[hotd0g] photos-grant \(normalizePath(path))：\(ok ? "OK" : "失败（\(result["detail"] as? String ?? "?")）")")
        try check(result)
        if let granted = result["path"] as? String, !granted.isEmpty {
            tokenLock.lock()
            consumedRoots.insert(normalizePath(granted))
            tokenLock.unlock()
        }
    }

    /// Picks the right grant route for a path:
    /// Container* / Media → PhotosFileProvider route; everything else → plain bookmark.
    static func grantAuto(_ path: String) throws {
        let norm = normalizePath(path)
        if norm.hasPrefix("/private/var/mobile/Container") || norm.hasPrefix("/private/var/mobile/Media") {
            try grantPhotos(norm)
        } else {
            try grant(norm)
        }
    }

    /// One-shot diagnostic probe used by the escape status UI.
    /// Returns a human-readable summary; does not throw.
    @discardableResult
    static func probe() -> String {
        if isUnsandboxed { return "未沙盒（TrollStore）" }
        do {
            try grant("/private/var/mobile/Library")
            return "OK（hotd0g）"
        } catch {
            return "失败：\(error.localizedDescription)"
        }
    }

    // MARK: - File I/O

    /// Reads a whole file, or nil when it does not exist.
    static func readOptional(_ path: String) throws -> Data? {
        if hasTokenCoverage(for: path) {
            let fd = open(path, O_RDONLY)
            if fd < 0 {
                if errno == ENOENT { return nil }
                throw Hotd0gError.io(String(cString: strerror(errno)) + " (open)")
            }
            defer { close(fd) }
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 16384)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    out.append(contentsOf: buf[0..<n])
                } else if n == 0 {
                    break
                } else {
                    throw Hotd0gError.io(String(cString: strerror(errno)) + " (read)")
                }
            }
            return out
        }
        let result = dict(hd_read_file(path))
        if result["ok"] as? Bool == true { return result["data"] as? Data ?? Data() }
        if (result["errnoValue"] as? NSNumber)?.int32Value == ENOENT { return nil }
        try check(result)
        return nil
    }

    /// Writes in place. The file must already exist (open without O_CREAT).
    static func write(_ path: String, _ data: Data) throws {
        if hasTokenCoverage(for: path) {
            let fd = open(path, O_WRONLY | O_TRUNC)
            guard fd >= 0 else {
                throw Hotd0gError.io(String(cString: strerror(errno)) + " (open)")
            }
            defer { close(fd) }
            var ok = true
            data.withUnsafeBytes { raw in
                var remaining = raw.count
                var base = raw.baseAddress
                while remaining > 0 {
                    let n = Darwin.write(fd, base, remaining)
                    if n <= 0 { ok = false; break }
                    remaining -= n
                    base = base?.advanced(by: n)
                }
            }
            fsync(fd)
            if !ok { throw Hotd0gError.io(String(cString: strerror(errno)) + " (write)") }
            return
        }
        try check(dict(hd_write_file(path, data)))
    }

    /// Writes, creating the file if needed: grant the parent directory, then
    /// open with O_CREAT. The consumed sandbox extension is process-wide, so the
    /// Darwin open here sees the same access the shim's own writes do.
    static func writeCreating(_ path: String, _ data: Data) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try grantAuto(dir)
        try openWriteCreate(path, data, regrantDir: dir)
    }

    private static func openWriteCreate(_ path: String, _ data: Data, regrantDir dir: String) throws {
        var fd = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        if fd < 0, errno == EACCES || errno == EPERM {
            try grantAuto(dir)
            fd = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
        }
        guard fd >= 0 else {
            throw Hotd0gError.io(String(cString: strerror(errno)) + " (open)")
        }
        defer { close(fd) }
        var ok = true
        data.withUnsafeBytes { raw in
            var remaining = raw.count
            var base = raw.baseAddress
            while remaining > 0 {
                let n = Darwin.write(fd, base, remaining)
                if n <= 0 { ok = false; break }
                remaining -= n
                base = base?.advanced(by: n)
            }
        }
        fsync(fd)
        if !ok { throw Hotd0gError.io(String(cString: strerror(errno)) + " (write)") }
    }

    /// Removes a file after granting its parent directory.
    static func remove(_ path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try grantAuto(dir)
        if unlink(path) != 0, errno != ENOENT {
            throw Hotd0gError.io(String(cString: strerror(errno)) + " (unlink)")
        }
    }

    static func fileExists(_ path: String) -> Bool {
        let norm = normalizePath(path)
        try? grantAuto((norm as NSString).deletingLastPathComponent)
        var st = stat()
        if stat(norm, &st) == 0 { return true }
        try? grantAuto("/private/var/mobile/Library")
        return stat(norm, &st) == 0
    }

    static func listDirectory(_ path: String) -> [String] {
        let norm = normalizePath(path)
        try? grantAuto(norm)
        var dp = opendir(norm)
        if dp == nil {
            try? grantAuto((norm as NSString).deletingLastPathComponent)
            dp = opendir(norm)
        }
        guard let dirp = dp else { return [] }
        defer { closedir(dirp) }
        var out: [String] = []
        while let ent = readdir(dirp) {
            let name = withUnsafePointer(to: ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." {
                out.append(name)
            }
        }
        return out.sorted()
    }

    // MARK: - Immutable flag

    static func isLocked(_ path: String) -> Bool? {
        let result = dict(hd_file_flags(path))
        guard result["ok"] as? Bool == true else { return nil }
        return (result["locked"] as? NSNumber)?.boolValue
    }

    static func setLocked(_ path: String, _ locked: Bool) throws {
        try check(dict(hd_set_file_locked(path, locked)))
    }

    // MARK: - Diagnostics / logging

    static func signingSummary() -> String {
        dict(hd_signing_info())["summary"] as? String ?? "unknown"
    }

    /// True when the signature's application-identifier belongs to another app.
    /// siriactionsd refuses such clients with 4097 on the first message, which
    /// looks like a permission bug but is really a signing-profile mismatch.
    static func bundleMismatch() -> Bool {
        (dict(hd_signing_info())["bundleMismatch"] as? NSNumber)?.boolValue ?? false
    }

    private static var loggerInstalled = false
    static func installLogger() {
        guard !loggerInstalled else { return }
        loggerInstalled = true
        hd_set_logger { _, message in
            guard let message else { return }
            LogStore.shared.append("[hotd0g] " + String(cString: message))
        }
    }
}
