// SPDX-License-Identifier: GPL-3.0-only
//
//  SecondStore.swift
//  All file operations for hiding / restoring the secondary cellular
//  status-bar item on iOS 27+.
//
//  Access chain (built on GestaltX's worse_query integration, GPL-3.0):
//  1. Resolve usable App Groups from the *actual signed* entitlements
//     (GXEntitlementsReader), falling back to the hard-coded group.
//  2. For each group, worse_query() swaps the group's Library/Caches for a
//     symlink to /private/var/mobile/Library/SpringBoard, asks containermanagerd
//     for a sandbox extension token, and consumes it. Once consumed the
//     extension is process-wide: plain POSIX open/read/write then reach the
//     SpringBoard directory.
//  3. Backup the original archive (if any) into
//     SpringBoard/.hidesecond/ (in-place backup survives app uninstall),
//     write or remove StatusBarOverrides.archive, release the extension.
//
//  SpringBoard reads the archive only in its launch sequence, so a respring
//  (NeoSpring) or reboot is required after every write.
//

import Foundation
import Combine

enum SecondError: LocalizedError {
    case osUnsupported
    case noAppGroup
    case escape(Int64, String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .osUnsupported:
            return "需要 iOS 27 或更高版本（iOS 26 及以下使用另一套 statusBarOverrides 机制，本 App 不支持）。"
        case .noAppGroup:
            return "签名中没有任何可用的 App Group。请用 SideStore / AltStore / Feather 等保留 App Group entitlement 的工具签名安装。"
        case .escape(let code, let detail):
            return "沙盒逃逸失败（worse_query 返回 \(code)）：\(detail)"
        case .io(let s):
            return "文件读写失败：\(s)"
        }
    }
}

struct SecondStatus: Equatable {
    var osSupported = false
    var escapeUsable = false
    var archiveExists = false
    var secondary = StatusBarArchive.SecondaryState()
    var hasBackup = false
    var backupDate: Date?
    var appliedDate: Date?
    var appliedAction: String?
    var appliedName: String?
    var groups: [String] = []
}

final class SecondStore: ObservableObject {
    static let shared = SecondStore()

    static let appGroup = "group.com.nightcat.kit"
    private static let springBoardDir = StatusBarArchive.dir

    @Published private(set) var status = SecondStatus()
    @Published private(set) var busy = false

    private let fm = FileManager.default
    private let log: LogStore
    private let groupLock = NSLock()

    init(log: LogStore = .shared) {
        self.log = log
    }

    // MARK: - Escape

    /// Consumes a sandbox extension covering the SpringBoard directory.
    /// Returns the handle; caller must worse_query_release() it when done.
    /// Handle == -1 means a hotd0g grant (process-wide, release is a no-op).
    private func acquireSpringBoardAccess(retries: Int = 0) throws -> (handle: Int64, group: String) {
        // Route 1: hotd0g (VoiceShortcuts bookmark route). On iOS 27.2
        // containermanagerd refuses to mint worse_query tokens for plain
        // /var/mobile paths (return=-6), but hotd0g covers them.
        //
        // 冷启动重试：重启后 Siri(siriactionsd)/FileProvider 守护进程处于冷态，
        // 首次 resolveBookmarkData 会超时（优雅失败，非崩溃）。等 1.5 秒让
        // launchd 把守护进程拉起来后重试一次，能消掉大量"重启后首次写入失效"。
        var hotd0gFailed = ""
        let attempts = max(0, retries) + 1
        for attempt in 0..<attempts {
            do {
                Hotd0g.installLogger()
                try Hotd0g.grant(Self.springBoardDir)
                log.append("[escape] hotd0g 通道成功（SpringBoard）")
                return (-1, "hotd0g")
            } catch {
                hotd0gFailed = error.localizedDescription
                log.append("[escape] hotd0g 通道失败（第 \(attempt + 1) 次）：\(hotd0gFailed)")
            }
            if attempt + 1 < attempts, !Thread.isMainThread {
                log.append("[escape] 守护进程冷启动，1.5 秒后重试…")
                Thread.sleep(forTimeInterval: 1.5)
            }
        }

        // Route 2: worse_query fallback (works for container-managed targets
        // and on iOS versions where the token mint is still permissive).
        let candidates = Self.candidateGroups()
        guard !candidates.isEmpty else { throw SecondError.noAppGroup }
        log.append("[escape] 可用 App Group：\(candidates.joined(separator: ", "))")

        var lastCode: Int64 = -1
        var lastDetail = ""
        for group in candidates {
            // 分步诊断：先单独探测 containerURL，把"拿不到容器"与
            // "containermanagerd 拒绝查询"区分开。
            let probed = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            log.append("[escape] 探测 \(group)：containerURL \(probed != nil ? "OK" : "nil")")

            // (path, group, alt_flags, create_dir) — create_dir=true skips the
            // unprivileged preflight stat, which a sandboxed app cannot do on
            // /var/mobile/Library/SpringBoard.
            var handle = worse_query(Self.springBoardDir, group, false, true)
            if handle < 0 {
                // iOS 26.x needs different flags; try the alternate set once.
                handle = worse_query(Self.springBoardDir, group, true, true)
            }
            if handle >= 0 {
                log.append("[escape] 成功：group=\(group) handle=\(handle)")
                return (handle, group)
            }
            lastCode = handle
            lastDetail = "group=\(group)"
            log.append("[escape] group=\(group) 失败，返回 \(handle)")
        }
        // 冷启动提示：两条通道都失败时，最可能是重启后守护进程冷态。
        let hint = "（若刚重启过，请先打开一次「快捷指令」和「文件」App 预热系统助手，再回本页重试）"
        throw SecondError.escape(lastCode, lastDetail + hint)
    }

    static func candidateGroups() -> [String] {
        var groups = GXEntitlementsReader.usableAppGroups()
        if !groups.contains(appGroup) { groups.append(appGroup) }
        // Deduplicate, keep signature-provided groups first.
        var seen = Set<String>()
        return groups.filter { seen.insert($0).inserted }
    }

    // MARK: - POSIX helpers (valid while a consumed extension is process-wide)

    private func readFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 { out.append(contentsOf: buf[0..<n]) } else { break }
        }
        return out
    }

    private func writeFile(_ path: String, _ data: Data, create: Bool) throws {
        let flags: Int32 = create ? (O_CREAT | O_WRONLY | O_TRUNC) : (O_WRONLY | O_TRUNC)
        let fd = open(path, flags, 0o644)
        guard fd >= 0 else {
            throw SecondError.io("open \(path): " + String(cString: strerror(errno)))
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            var remaining = raw.count
            var base = raw.baseAddress
            while remaining > 0 {
                let n = write(fd, base, remaining)
                guard n > 0 else {
                    throw SecondError.io("write \(path): " + String(cString: strerror(errno)))
                }
                remaining -= n
                base = base?.advanced(by: n)
            }
        }
        fsync(fd)
    }

    private func modificationDate(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970:
            TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    private func ensureBackupDir() throws {
        if mkdir(StatusBarArchive.backupDir, 0o755) != 0 && errno != EEXIST {
            throw SecondError.io("mkdir .hidesecond: " + String(cString: strerror(errno)))
        }
    }

    // MARK: - State file

    struct StateFile: Codable {
        var action: String
        var date: Date
        var name: String?
    }

    private func writeState(_ state: StateFile) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(state) {
            try? writeFile(StatusBarArchive.statePath, data, create: true)
        }
    }

    private func readState() -> StateFile? {
        guard let data = readFile(StatusBarArchive.statePath) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(StateFile.self, from: data)
    }

    // MARK: - Operations

    func refresh() {
        guard !busy else { return }
        var st = SecondStatus()
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        st.osSupported = major >= 27
        st.groups = Self.candidateGroups()

        // Escape probe is only meaningful on device; on the simulator skip it.
        #if !targetEnvironment(simulator)
        if st.osSupported, let (handle, _) = try? acquireSpringBoardAccess() {
            worse_query_release(handle)
            st.escapeUsable = true
        }
        #endif

        // Reading needs the extension too (sandboxed app cannot stat the dir).
        if st.escapeUsable {
            if let (handle, _) = try? acquireSpringBoardAccess() {
                defer { worse_query_release(handle) }
                if let data = readFile(StatusBarArchive.path) {
                    st.archiveExists = true
                    st.secondary = StatusBarArchive.secondaryState(from: data) ?? .init()
                }
                var backupSt = stat()
                if lstat(StatusBarArchive.backupPath, &backupSt) == 0 {
                    st.hasBackup = true
                    st.backupDate = modificationDate(StatusBarArchive.backupPath)
                }
                let state = readState()
                st.appliedDate = state?.date
                st.appliedAction = state?.action
                st.appliedName = state?.name
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.status = st
        }
    }

    /// Writes the hide profile. Replaces the whole archive — any previous
    /// overrides (from Facet / Nugget / other tools) are backed up first.
    /// `disabled` writes the enabled=false fallback shape instead of NOSTATUS.
    func hide(disabled: Bool = false, name: String? = nil) throws {
        try run(disabled ? "hide(disabled)" : "hide") {
            try ensureBackupDir()
            // Back up the original archive once (do not overwrite an existing
            // backup with an already-modified archive).
            if !fm.fileExists(atPath: StatusBarArchive.backupPath),
               let original = readFile(StatusBarArchive.path) {
                try writeFile(StatusBarArchive.backupPath, original, create: true)
                log.append("[backup] 原档案已备份到 .hidesecond/StatusBarOverrides.archive.orig")
            }
            let payload = StatusBarArchive.hideSecondaryData(disabled: disabled, name: name)
            try writeFile(StatusBarArchive.path, payload, create: true)
            // 读回校验：确认字节确实落盘（写失败时立刻暴露，不再无声回实时）
            guard let readback = readFile(StatusBarArchive.path), readback == payload else {
                throw SecondError.io("写后读校验失败：StatusBarOverrides.archive")
            }
            writeState(StateFile(action: disabled ? "hide-disabled" : "hide", date: Date(), name: name))
            log.append("[write] 副卡隐藏档案已写入并校验（\(payload.count)B，\(disabled ? "disabled 形态" : "NOSTATUS+名称 形态")）")
        }
    }

    /// 写入完整美化档案（状态栏美化）。整份替换：未开启的条目缺席透传实时数据。
    func applyBeautify(_ config: StatusBarConfig) throws {
        guard config.hasAnyArchiveOverride else {
            throw SecondError.io("没有开启任何美化项")
        }
        guard let data = StatusBarArchive.data(from: config), !data.isEmpty else {
            throw SecondError.io("无法构建 StatusBarOverrides.archive")
        }
        try run("beautify") {
            try ensureBackupDir()
            if !fm.fileExists(atPath: StatusBarArchive.backupPath),
               let original = readFile(StatusBarArchive.path) {
                try writeFile(StatusBarArchive.backupPath, original, create: true)
                log.append("[backup] 原档案已备份到 .hidesecond/StatusBarOverrides.archive.orig")
            }
            try writeFile(StatusBarArchive.path, data, create: true)
            // 读回校验
            guard let readback = readFile(StatusBarArchive.path), readback == data else {
                throw SecondError.io("写后读校验失败：StatusBarOverrides.archive")
            }
            writeState(StateFile(action: "beautify", date: Date(), name: nil))
            log.append("[write] 美化档案已写入并校验（\(data.count)B）")
        }
    }

    /// 恢复原生状态：直接删除覆盖档案（同时清掉旧版 statusBarOverrides）。
    /// 不再把 .hidesecond 备份写回 —— 备份可能本身就是本 App 早期写入的隐藏档案，
    /// 写回只会"恢复成隐藏态"，而不是真正的空心/原生信号。
    /// 删完必须**立刻重启手机**（不要只注销：注销时 systemstatusd 会把缓存的旧覆盖写回磁盘）。
    func restore() throws {
        try run("restore") {
            var removed = 0
            if unlink(StatusBarArchive.path) == 0 {
                removed += 1
            } else if errno != ENOENT {
                throw SecondError.io("unlink StatusBarOverrides.archive: " + String(cString: strerror(errno)))
            }
            if unlink(StatusBarArchive.legacyPath) == 0 { removed += 1 }
            // 备份文件保留在 .hidesecond/ 仅作参考，不做自动写回
            writeState(StateFile(action: "restore", date: Date(), name: nil))
            log.append("[restore] 已删除覆盖档案 \(removed) 个文件（备份保留在 .hidesecond/）→ 立刻重启手机生效，不要只注销")
        }
    }

    private func run(_ action: String, _ body: () throws -> Void) throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
            throw SecondError.osUnsupported
        }
        DispatchQueue.main.async { self.busy = true }
        defer { DispatchQueue.main.async { self.busy = false } }
        let (handle, _) = try acquireSpringBoardAccess(retries: 1)
        defer { worse_query_release(handle) }
        do {
            try body()
        } catch {
            log.append("[err] \(action): \(error.localizedDescription)")
            throw error
        }
        log.append("[done] \(action) 完成，注销后生效")
    }

    // MARK: - 诊断导出

    /// 诊断比对用的名称参数（与最近一次写入一致，UI 设置；默认 nil 即纯缺省形态）
    var diagnosticsName: String? = nil

    /// 把磁盘上的覆盖档案现状打包成文本（进剪贴板，远程判读用）：
    /// 主档案大小/mtime/解析出的副卡条目形态/hex 头部、备份档案、state.json。
    func exportDiagnostics() -> String {
        var out = "NC-DIAG-BEGIN\n"
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let mtime = { (tv: time_t) in f.string(from: Date(timeIntervalSince1970: TimeInterval(tv))) }
        out += "now: \(f.string(from: Date()))\n"
        guard let (handle, _) = try? acquireSpringBoardAccess() else {
            out += "escape: ACQUIRE FAILED\nNC-DIAG-END"
            return out
        }
        defer { worse_query_release(handle) }

        var st = stat()
        if lstat(StatusBarArchive.path, &st) == 0 {
            out += "main: size=\(st.st_size) mtime=\(mtime(st.st_mtimespec.tv_sec)) mode=\(String(st.st_mode & 0o7777, radix: 8))\n"
            if let data = readFile(StatusBarArchive.path) {
                let parsed = StatusBarArchive.secondaryState(from: data)
                var shape = "unparseable"
                if data == StatusBarArchive.hideSecondaryData() { shape = "NOSTATUS(ours)" }
                else if data == StatusBarArchive.hideSecondaryData(disabled: true) { shape = "DISABLED(ours)" }
                else if data == StatusBarArchive.hideSecondaryData(name: diagnosticsName) { shape = "NOSTATUS+NAME(ours)" }
                else if data == StatusBarArchive.hideSecondaryData(disabled: true, name: diagnosticsName) { shape = "DISABLED+NAME(ours)" }
                else if let p = parsed { shape = "other: entry=\(p.entryPresent) enabled=\(p.enabled) name=\(p.name ?? "-") hideSem=\(p.isOurHideProfile)" }
                out += "mainShape: \(shape)\n"
                out += "mainHex0_192: \(data.prefix(192).map { String(format: "%02x", $0) }.joined())\n"
                out += "mainB64: \(data.base64EncodedString())\n"
            } else {
                out += "mainData: READ FAILED\n"
            }
        } else {
            out += "main: MISSING\n"
        }

        if lstat(StatusBarArchive.legacyPath, &st) == 0 {
            out += "legacy: size=\(st.st_size) mtime=\(mtime(st.st_mtimespec.tv_sec)) mode=\(String(st.st_mode & 0o7777, radix: 8))\n"
        } else {
            out += "legacy: MISSING\n"
        }

        if lstat(StatusBarArchive.backupPath, &st) == 0 {
            out += "backup: size=\(st.st_size) mtime=\(mtime(st.st_mtimespec.tv_sec))\n"
            if let data = readFile(StatusBarArchive.backupPath) {
                let parsed = StatusBarArchive.secondaryState(from: data)
                out += "backupState: \(parsed.map { "entry=\($0.entryPresent) enabled=\($0.enabled) name=\($0.name ?? "-")" } ?? "unparseable")\n"
            }
        } else {
            out += "backup: MISSING\n"
        }

        if let s = readState() {
            out += "stateJson: action=\(s.action) date=\(f.string(from: s.date))\n"
        } else {
            out += "stateJson: none\n"
        }
        out += "NC-DIAG-END"
        return out
    }
}
