// SPDX-License-Identifier: GPL-3.0-only
//
//  CarrierStore.swift
//  Carrier Bundle Overlay 特征开关的全部文件操作（iOS 27+ 无根环境）。
//
//  访问链（与 HideSecond 同源的 worse_query 集成，GPL-3.0）：
//  1. GXEntitlementsReader 从实际签名里取可用 App Group。
//  2. worse_query() 把 App Group 容器的 Library/Caches 换成指向
//     /private/var/mobile/Library/Carrier Bundles/Overlay 的软链接，
//     向 containermanagerd 申请沙盒扩展令牌并消费；扩展进程级生效后，
//     直接用 POSIX open/read/write/chmod 读写 Overlay。
//  3. 写入前把原文件备份到 Overlay/.qpe5g/（原位备份，卸载 App 不丢），
//     一键还原。
//
//  机制依据：
//  - FiveA（leixueyang/FiveA）：Overlay plist 修改 Show5GStandaloneSwitch /
//    ShowVoNRSwitch / DataIndicatorOverrideForNRMmwave，目录锁 0555 防
//    CommCenter 重启后重写（我们解锁恢复 0755，对齐 LockIPCC27 的行为）。
//  - LockIPCC27 v2.11 逆向：同目录路线（_IPCCFindOverlayFile / 锁权限）。
//
//  注意：CommCenter 仅在开机时读取 Overlay，写入后必须重启手机生效。
//

import Foundation
import Combine
import CoreTelephony

enum CarrierError: LocalizedError {
    case osUnsupported
    case noAppGroup
    case escape(Int64, String)
    case io(String)
    case noOverlayDir
    case noMatchedFiles(String)

    var errorDescription: String? {
        switch self {
        case .osUnsupported:
            return "需要 iOS 27 或更高版本。"
        case .noAppGroup:
            return "签名中没有任何可用的 App Group。请用 SideStore / AltStore / Feather 等保留 App Group entitlement 的工具签名安装。"
        case .escape(let code, let detail):
            return "沙盒逃逸失败（worse_query 返回 \(code)）：\(detail)"
        case .io(let s):
            return "文件操作失败：\(s)"
        case .noOverlayDir:
            return "未找到 Carrier Bundles/Overlay 目录。请先插卡激活过运营商配置（或先用 LockIPCC27 装 QPE bundle），再使用本工具。"
        case .noMatchedFiles(let plmn):
            return "Overlay 中没有匹配 PLMN \(plmn) 的文件。请核对 PLMN（设置→蜂窝网络→关于本机可查 MCC+MNC）。"
        }
    }
}

struct OverlayFile: Identifiable, Equatable {
    let name: String
    let path: String
    let size: Int
    let matched: Bool
    var selected: Bool
    var state: OverlayFeatureState
    var id: String { name }
}

struct CarrierStatus: Equatable {
    var osSupported = false
    var escapeUsable = false
    var overlayReachable = false
    var dirLocked = false
    var dirMode: String = "-"
    var backupCount = 0
    var groups: [String] = []
    var detectedPLMNs: [String] = []
    var files: [OverlayFile] = []
}

final class CarrierStore: ObservableObject {
    static let shared = CarrierStore()

    static let appGroup = "group.com.nightcat.kit"
    static let carrierBundlesDir = "/private/var/mobile/Library/Carrier Bundles"
    static let overlayDir = carrierBundlesDir + "/Overlay"
    static let backupDir = overlayDir + "/.qpe5g"

    @Published private(set) var status = CarrierStatus()
    @Published private(set) var busy = false

    private let fm = FileManager.default
    private let log: LogStore
    private let groupLock = NSLock()

    init(log: LogStore = .shared) {
        self.log = log
    }

    // MARK: - Escape

    /// 消费一个覆盖 Overlay 目录的沙盒扩展；用完必须 worse_query_release。
    /// Handle == -1 表示 hotd0g 授权（进程级，release 是 no-op）。
    private func acquireOverlayAccess(createDir: Bool = false) throws -> (handle: Int64, group: String) {
        // Route 1: hotd0g — iOS 27.2 上 containermanagerd 不给裸 /var/mobile
        // 路径签发 worse_query token（-6），hotd0g 的书签路线可以。
        do {
            Hotd0g.installLogger()
            try Hotd0g.grant(Self.overlayDir)
            log.append("[escape] hotd0g 通道成功（Overlay）")
            return (-1, "hotd0g")
        } catch {
            log.append("[escape] hotd0g 通道失败：\(error.localizedDescription)")
        }

        // Route 2: worse_query fallback。
        let candidates = Self.candidateGroups()
        guard !candidates.isEmpty else { throw CarrierError.noAppGroup }
        log.append("[escape] 可用 App Group：\(candidates.joined(separator: ", "))")

        var lastCode: Int64 = -1
        var lastDetail = ""
        for group in candidates {
            var handle = worse_query(Self.overlayDir, group, false, createDir)
            if handle < 0 {
                handle = worse_query(Self.overlayDir, group, true, createDir)
            }
            if handle >= 0 {
                log.append("[escape] 成功：group=\(group) handle=\(handle)")
                return (handle, group)
            }
            lastCode = handle
            lastDetail = "group=\(group)"
            log.append("[escape] group=\(group) 失败，返回 \(handle)")
        }
        if lastCode == -255 {
            throw CarrierError.noOverlayDir
        }
        throw CarrierError.escape(lastCode, lastDetail)
    }

    static func candidateGroups() -> [String] {
        var groups = GXEntitlementsReader.usableAppGroups()
        if !groups.contains(appGroup) { groups.append(appGroup) }
        var seen = Set<String>()
        return groups.filter { seen.insert($0).inserted }
    }

    // MARK: - POSIX helpers

    private func readFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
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
            throw CarrierError.io("open \(path): " + String(cString: strerror(errno)))
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            var remaining = raw.count
            var base = raw.baseAddress
            while remaining > 0 {
                let n = write(fd, base, remaining)
                guard n > 0 else {
                    throw CarrierError.io("write \(path): " + String(cString: strerror(errno)))
                }
                remaining -= n
                base = base?.advanced(by: n)
            }
        }
        fsync(fd)
    }

    private func mode(_ path: String) -> mode_t? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return st.st_mode & 0o7777
    }

    private func fileSize(_ path: String) -> Int {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        return Int(st.st_size)
    }

    private func listDir(_ dir: String) -> [String] {
        guard let dh = opendir(dir) else { return [] }
        defer { closedir(dh) }
        var names: [String] = []
        while let entry = readdir(dh) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            names.append(name)
        }
        return names.sorted()
    }

    private func ensureDir(_ path: String) throws {
        if mkdir(path, 0o755) != 0 && errno != EEXIST {
            throw CarrierError.io("mkdir \(path): " + String(cString: strerror(errno)))
        }
    }

    // MARK: - PLMN 匹配（词边界：两侧不能是数字，避免 46001 误配 460011）

    static func fileNameMatches(_ name: String, plmn: String) -> Bool {
        guard !plmn.isEmpty, !name.hasPrefix(".") else { return false }
        var searchStart = name.startIndex
        while let r = name.range(of: plmn, range: searchStart..<name.endIndex) {
            let beforeOK = r.lowerBound == name.startIndex
                || !name[name.index(before: r.lowerBound)].isNumber
            let afterIdx = r.upperBound
            let afterOK = afterIdx == name.endIndex
                || !name[afterIdx].isNumber
            if beforeOK && afterOK { return true }
            // 无论是否命中，搜索起点都必须前进，避免死循环
            searchStart = name.index(after: r.lowerBound)
            if searchStart >= name.endIndex { break }
        }
        return false
    }

    // MARK: - plist 读改写

    private static func plistFormat(_ data: Data) -> PropertyListSerialization.PropertyListFormat {
        if data.starts(with: Data("bplist00".utf8)) { return .binary }
        return .xml
    }

    private func featureState(from dict: [String: Any]) -> OverlayFeatureState {
        var s = OverlayFeatureState()
        if let arr = dict[OverlayKeys.intlDataRoamingAllowed] as? [Any],
           !arr.isEmpty { s.freeRoaming = true }
        if (dict[OverlayKeys.show5GStandaloneSwitch] as? Bool) == true { s.standalone5G = true }
        if (dict[OverlayKeys.showVoNRSwitch] as? Bool) == true { s.voNR = true }
        if dict[OverlayKeys.dataIndicatorOverrideForNRMmwave] as? String == OverlayKeys.nrPlusValue {
            s.show5GA = true
        }
        return s
    }

    /// 把选项写进一份 overlay plist（原地合并/删除键）。
    private func applyOptions(_ dict: inout [String: Any], options: CarrierOptions) {
        // 免漫游
        if options.freeRoaming {
            dict[OverlayKeys.intlDataRoamingAllowed] = OverlayKeys.domesticPLMNs
        } else {
            dict.removeValue(forKey: OverlayKeys.intlDataRoamingAllowed)
        }
        // 独立 5G（SA）
        if options.standalone5G {
            dict[OverlayKeys.show5GStandaloneSwitch] = true
            dict[OverlayKeys.supports5GStandalone] = true
            dict[OverlayKeys.enable5GStandaloneByDefault] = true
        } else {
            dict.removeValue(forKey: OverlayKeys.show5GStandaloneSwitch)
            dict.removeValue(forKey: OverlayKeys.supports5GStandalone)
            dict.removeValue(forKey: OverlayKeys.enable5GStandaloneByDefault)
        }
        // 5G 高清通话（VoNR）
        if options.voNR {
            dict[OverlayKeys.showVoNRSwitch] = true
            dict[OverlayKeys.supportsVoNR] = true
            dict[OverlayKeys.enableVoNRByDefault] = true
        } else {
            dict.removeValue(forKey: OverlayKeys.showVoNRSwitch)
            dict.removeValue(forKey: OverlayKeys.supportsVoNR)
            dict.removeValue(forKey: OverlayKeys.enableVoNRByDefault)
        }
        // 状态栏 5G+（5G-A 路线显示）
        if options.show5GA {
            dict[OverlayKeys.dataIndicatorOverrideForNRMmwave] = OverlayKeys.nrPlusValue
        } else {
            dict.removeValue(forKey: OverlayKeys.dataIndicatorOverrideForNRMmwave)
        }
    }

    // MARK: - 状态刷新

    func refresh(plmn: String) {
        guard !busy else { return }
        var st = CarrierStatus()
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        st.osSupported = major >= 27
        st.groups = Self.candidateGroups()
        st.detectedPLMNs = Self.detectedPLMNs()

        #if !targetEnvironment(simulator)
        if st.osSupported, let (handle, _) = try? acquireOverlayAccess() {
            worse_query_release(handle)
            st.escapeUsable = true
        }
        #endif

        if st.escapeUsable {
            if let (handle, _) = try? acquireOverlayAccess() {
                defer { worse_query_release(handle) }
                st.overlayReachable = true
                if let m = mode(Self.overlayDir) {
                    st.dirMode = String(format: "%o", m)
                    st.dirLocked = (m & 0o222) == 0 // 无写位 = 锁定（0555）
                }
                var backups = 0
                for name in listDir(Self.backupDir) where !name.hasPrefix(".") {
                    backups += 1
                }
                st.backupCount = backups

                st.files = readOverlayFiles(plmn: plmn)
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.status = st
        }
    }

    /// 读取 Overlay 下全部 plist 并标注是否匹配 PLMN（调用方需已持有 Overlay 访问权）。
    private func readOverlayFiles(plmn: String) -> [OverlayFile] {
        var files: [OverlayFile] = []
        for name in listDir(Self.overlayDir) {
            guard !name.hasPrefix("."), name.hasSuffix(".plist") else { continue }
            let path = Self.overlayDir + "/" + name
            let matched = Self.fileNameMatches(name, plmn: plmn)
            var fstate = OverlayFeatureState()
            if let data = readFile(path),
               let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let dict = obj as? [String: Any] {
                fstate = featureState(from: dict)
            }
            files.append(OverlayFile(
                name: name, path: path, size: fileSize(path),
                matched: matched, selected: matched, state: fstate))
        }
        return files
    }

    /// UI 设置某个 overlay 文件的勾选状态。
    func setSelected(name: String, _ value: Bool) {
        status.files = status.files.map {
            var f = $0; if f.name == name { f.selected = value }; return f
        }
    }

    /// CoreTelephony 读各槽位的 MCC+MNC（拿不到就返回空，由用户手填）。
    static func detectedPLMNs() -> [String] {
        let info = CTTelephonyNetworkInfo()
        var out: Set<String> = []
        if let providers = info.serviceSubscriberCellularProviders {
            for (_, carrier) in providers {
                if let mcc = carrier.mobileCountryCode,
                   let mnc = carrier.mobileNetworkCode {
                    out.insert(mcc + mnc)
                }
            }
        }
        return out.sorted()
    }

    // MARK: - 权限锁（对齐 FiveA：锁 0555 防 CommCenter 重写；解锁 0755/0644）

    func setLocked(_ locked: Bool) throws {
        try run(locked ? "lock" : "unlock") {
            let dirMode: mode_t = locked ? 0o555 : 0o755
            if chmod(Self.overlayDir, dirMode) != 0 {
                throw CarrierError.io("chmod Overlay: " + String(cString: strerror(errno)))
            }
            for name in listDir(Self.overlayDir) {
                guard !name.hasPrefix(".") else { continue }
                let path = Self.overlayDir + "/" + name
                _ = chmod(path, locked ? 0o444 : 0o644)
            }
            log.append(locked
                ? "[lock] Overlay 已锁 0555/0444，重启后 CommCenter 不会重写"
                : "[unlock] Overlay 已解锁 0755/0644")
        }
    }

    // MARK: - 应用 / 还原

    /// 推荐配置：一键写入（独立 5G 开 + VoNR 开 + 免漫游 开 + 状态栏 5G+ 关）。
    static let recommendedOptions = CarrierOptions(
        freeRoaming: true, standalone5G: true, voNR: true, show5GA: false)

    /// 一键开启 5G（推荐）：自动读覆盖文件 → 优先选文件名匹配 PLMN 的，
    /// 一个都没匹配上就选全部 overlay 文件 → 写入推荐配置 → 重新锁权限。
    /// 不依赖 UI 勾选状态，也不要求先手动点「扫描」。
    func applyRecommended(plmn: String) throws {
        try run("apply-recommended") {
            let files = self.readOverlayFiles(plmn: plmn)
            guard !files.isEmpty else { throw CarrierError.noOverlayDir }
            let matched = files.filter { $0.matched }
            let targets = matched.isEmpty ? files : matched
            try self.applyFiles(targets, options: Self.recommendedOptions, plmn: plmn)
            let chosen = Set(targets.map { $0.name })
            DispatchQueue.main.async {
                self.status.files = files.map {
                    var f = $0; f.selected = chosen.contains(f.name); return f
                }
            }
            self.log.append("[一键] 已选 \(targets.count) 个文件（\(targets.map { $0.name }.joined(separator: ", "))）"
                + (matched.isEmpty ? "；文件名未匹配 PLMN \(plmn)，已回退为全部 overlay 文件" : ""))
        }
    }

    /// 把选项写入所选 overlay 文件。自动处理：目录锁 → 备份 → 写入 → 重新锁。
    func apply(options: CarrierOptions, plmn: String) throws {
        try run("apply") {
            let targets = self.status.files.filter { $0.selected }
            try self.applyFiles(targets, options: options, plmn: plmn)
        }
    }

    private func applyFiles(_ targets: [OverlayFile], options: CarrierOptions, plmn: String) throws {
        guard !targets.isEmpty else { throw CarrierError.noMatchedFiles(plmn) }
        let wasLocked = (mode(Self.overlayDir).map { ($0 & 0o222) == 0 } ?? false)

        if wasLocked {
            log.append("[apply] 目录处于锁定状态，先临时解锁")
            try unlockForWrite()
        }
        try ensureDir(Self.backupDir)

        var written = 0
        for file in targets {
            // 备份（只备一次原版，不覆盖已有备份）
            let backupPath = Self.backupDir + "/" + file.name + ".orig"
            if mode(backupPath) == nil, let original = readFile(file.path) {
                try writeFile(backupPath, original, create: true)
                log.append("[backup] \(file.name) 已备份到 Overlay/.qpe5g/")
            }
            guard let data = readFile(file.path),
                  let obj = try? PropertyListSerialization.propertyList(
                    from: data, options: [.mutableContainersAndLeaves], format: nil),
                  var dict = obj as? [String: Any] else {
                log.append("[skip] \(file.name) 不是可解析的 plist，跳过")
                continue
            }
            applyOptions(&dict, options: options)
            let fmt = Self.plistFormat(data)
            let out = try PropertyListSerialization.data(
                fromPropertyList: dict, format: fmt, options: 0)
            // 原地覆盖（文件可能被锁成 0444，先恢复写位）
            _ = chmod(file.path, 0o644)
            try writeFile(file.path, out, create: false)
            written += 1
            log.append("[write] \(file.name)：已写入（免漫游=\(options.freeRoaming ? "开" : "关") 独立5G=\(options.standalone5G ? "开" : "关") VoNR=\(options.voNR ? "开" : "关") 状态栏5G+=\(options.show5GA ? "开" : "关")）")
        }

        if wasLocked {
            log.append("[apply] 恢复锁权限")
            try chmodDir(0o555, files: 0o444)
        }
        guard written > 0 else {
            throw CarrierError.io("没有任何文件被写入")
        }
        log.append("[done] 已写入 \(written) 个 overlay 文件；**重启手机**后 CommCenter 才会读取新配置")
    }

    /// 从原位备份还原全部 overlay 文件，并解除锁定。
    func restore() throws {
        try run("restore") {
            let backups = listDir(Self.backupDir).filter { $0.hasSuffix(".orig") }
            guard !backups.isEmpty else {
                log.append("[restore] 没有任何备份可还原")
                return
            }
            try unlockForWrite()
            var restored = 0
            for name in backups {
                let original = String(name.dropLast(5)) // 去掉 ".orig"
                let backupPath = Self.backupDir + "/" + name
                let targetPath = Self.overlayDir + "/" + original
                guard let data = readFile(backupPath) else { continue }
                _ = chmod(targetPath, 0o644)
                try writeFile(targetPath, data, create: false)
                restored += 1
                log.append("[restore] \(original) 已还原")
            }
            log.append("[done] 已还原 \(restored) 个文件；重启手机生效")
        }
    }

    // MARK: - 内部小工具

    private func unlockForWrite() throws {
        try chmodDir(0o755, files: 0o644)
        log.append("[apply] Overlay 临时解锁 0755/0644")
    }

    private func chmodDir(_ dirMode: mode_t, files: mode_t) throws {
        // 诊断：chmod 前记录 Overlay 目录的属主/权限/标志，定位 EPERM 根因。
        var st = stat()
        if stat(Self.overlayDir, &st) == 0 {
            let modeBits = st.st_mode & 0o7777
            let flags = st.st_flags
            log.append("[diag] Overlay stat: mode=0o\(String(modeBits, radix: 8)) uid=\(st.st_uid) gid=\(st.st_gid) flags=0x\(String(flags, radix: 16))")
            // 若被加了不可变标志，chmod 必 EPERM，先走 shim 的 chflags 清掉（自带 grant 续期与重试）。
            if (flags & 0x2) != 0 {
                do {
                    try Hotd0g.setLocked(Self.overlayDir, false)
                    log.append("[diag] Overlay UF_IMMUTABLE 已通过 shim 清除")
                } catch {
                    log.append("[diag] Overlay chflags 清除失败: \(error.localizedDescription)")
                }
            }
        }
        if chmod(Self.overlayDir, dirMode) != 0 {
            throw CarrierError.io("chmod Overlay: " + String(cString: strerror(errno)))
        }
        for name in listDir(Self.overlayDir) {
            guard !name.hasPrefix(".") else { continue }
            _ = chmod(Self.overlayDir + "/" + name, files)
        }
    }

    private func run(_ action: String, _ body: () throws -> Void) throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
            throw CarrierError.osUnsupported
        }
        DispatchQueue.main.async { self.busy = true }
        defer { DispatchQueue.main.async { self.busy = false } }
        let (handle, _) = try acquireOverlayAccess()
        defer { worse_query_release(handle) }
        do {
            try body()
        } catch {
            log.append("[err] \(action): \(error.localizedDescription)")
            throw error
        }
    }

    // MARK: - 副卡省电（锁 IPCC · 版本号改写）

    struct CarrierPrefsFile: Identifiable, Equatable {
        let path: String
        let name: String
        var versionKey: String?
        var version: String?
        var id: String { path }
    }

    struct IPCCPrefsStatus: Equatable {
        var files: [CarrierPrefsFile] = []
        var bundlesLocked = false
        var scanned = false
    }

    @Published private(set) var ipccPrefs = IPCCPrefsStatus()

    private static let ipccPrefsDirs = [
        carrierBundlesDir + "/Library/Preferences",
        carrierBundlesDir + "/iPhone/Library/Preferences",
        carrierBundlesDir,
    ]
    /// 版本号改写锁定标记（防重复追加）
    private static let ipccSuffixMarker = ";nc"
    private static let ipccBundleLockFlag = carrierBundlesDir + "/.nc_ipcc_locked"

    /// 授权 Carrier Bundles 根目录（进程级 hotd0g），然后扫 preferences。
    func refreshIPCCPrefs() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            var st = IPCCPrefsStatus()
            st.files = self.scanIPCCPrefs()
            st.bundlesLocked = Self.ipccBundlesLockedOnDisk()
            st.scanned = true
            DispatchQueue.main.async {
                self.ipccPrefs = st
                self.log.append("[ipcc] 副卡省电：检测到 \(st.files.count) 份运营商 preferences\(st.bundlesLocked ? "（目录已锁定）" : "")")
            }
        }
    }

    /// 同步扫描 com.apple.carrier_*.plist（调用前需已授权 Carrier Bundles 根目录）。
    private func scanIPCCPrefs() -> [CarrierPrefsFile] {
        var out: [CarrierPrefsFile] = []
        var seen = Set<String>()
        for dir in Self.ipccPrefsDirs {
            for name in listDir(dir) where name.hasPrefix("com.apple.carrier_") && name.hasSuffix(".plist") {
                guard seen.insert(name).inserted else { continue }
                let path = dir + "/" + name
                var f = CarrierPrefsFile(path: path, name: name, versionKey: nil, version: nil)
                if let data = readFile(path),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                    for (key, value) in plist {
                        if key.lowercased().contains("version"), let s = value as? String {
                            f.versionKey = key
                            f.version = s
                            break
                        }
                        if key.lowercased().contains("version"), let n = value as? Int {
                            f.versionKey = key
                            f.version = String(n)
                            break
                        }
                    }
                }
                out.append(f)
            }
            if !out.isEmpty { break }  // 命中第一个有效目录即可
        }
        return out
    }

    private static func ipccBundlesLockedOnDisk() -> Bool {
        var st = stat()
        // 以目录真实权限为准（无写位 = 已锁 0555）；标记文件只作兜底，避免"标记还在但目录已解锁"误报。
        if stat(carrierBundlesDir, &st) == 0 { return (st.st_mode & 0o222) == 0 }
        if lstat(ipccBundleLockFlag, &st) == 0 { return true }
        return false
    }

    /// 版本号改写：`mode` = "digit"（追加 1 位数字，主卡无服务时用）或
    /// "letter"（追加英文字母，教程推荐写法）。先备份再写回并读回校验。
    private func bumpIPCCVersionFile(_ file: CarrierPrefsFile, mode: String) throws {
        guard let data = readFile(file.path),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { throw CarrierError.io("读取 \(file.name) 失败") }
        var mutable = plist
        guard let key = file.versionKey, let old = file.version else {
            throw CarrierError.io("\(file.name) 里没找到版本号键")
        }
        // 已带标记后缀 → 先剥掉再加新的，防越加越长
        var base = old
        if base.hasSuffix(Self.ipccSuffixMarker) {
            base = String(base.dropLast(Self.ipccSuffixMarker.count))
        }
        let suffix: String
        switch mode {
        case "digit": suffix = "1" + Self.ipccSuffixMarker
        case "letter": suffix = "A" + Self.ipccSuffixMarker
        default: throw CarrierError.io("未知改写模式 \(mode)")
        }
        let newVersion = base + suffix
        mutable[key] = newVersion
        // 备份原文件（只备份原始版本，标记在尾部的不覆盖备份）
        let backup = Self.backupDir + "/" + file.name + ".orig"
        if self.mode(backup) == nil {
            try writeFile(backup, data, create: true)
        }
        let out = try PropertyListSerialization.data(fromPropertyList: mutable, format: .binary, options: 0)
        clearImmutableIfNeeded(file.path)
        _ = chmod(file.path, 0o644)
        try writeFile(file.path, out, create: false)
        guard let check = readFile(file.path), check == out else {
            throw CarrierError.io("写后读校验失败：\(file.name)")
        }
        log.append("[ipcc] \(file.name) 版本号 \(old) → \(newVersion)（重启手机生效；若主卡无服务改用「追加数字」）")
    }

    func bumpIPCCVersion(_ file: CarrierPrefsFile, mode: String) throws {
        try run("ipcc-version(\(mode))") {
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            try self.bumpIPCCVersionFile(file, mode: mode)
        }
    }

    /// 还原某份 preferences 的原始版本
    func restoreIPCCVersion(_ file: CarrierPrefsFile) throws {
        try run("ipcc-restore") {
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            let backup = Self.backupDir + "/" + file.name + ".orig"
            guard let data = self.readFile(backup) else {
                throw CarrierError.io("没有 \(file.name) 的备份")
            }
            self.clearImmutableIfNeeded(file.path)
            _ = chmod(file.path, 0o644)
            try self.writeFile(file.path, data, create: false)
            guard let check = self.readFile(file.path), check == data else {
                throw CarrierError.io("写后读校验失败：\(file.name)")
            }
            self.log.append("[ipcc] \(file.name) 已还原原始版本；重启手机生效")
        }
    }

    /// 诊断用：路径 stat 摘要（权限 / 属主 / 标志）
    private func pathDiag(_ path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0 else { return "stat失败(errno=\(errno))" }
        return "mode=0o\(String(st.st_mode & 0o7777, radix: 8)) uid=\(st.st_uid) flags=0x\(String(st.st_flags, radix: 16))"
    }

    /// 被加了 UF_IMMUTABLE 标志的目录/文件，chmod 必 EPERM；先用 hotd0g shim 清掉。
    private func clearImmutableIfNeeded(_ path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return }
        guard (st.st_flags & 0x2) != 0 else { return }
        do {
            try Hotd0g.setLocked(path, false)
            log.append("[ipcc] 已清除不可变标志（UF_IMMUTABLE）：\(path)")
        } catch {
            log.append("[ipcc] 清除不可变标志失败：\(error.localizedDescription)")
        }
    }

    /// 锁定 Carrier Bundles（0555）防系统重刷 IPCC；解锁恢复 0755。
    /// 幂等：目录已经是只读（无写位）时直接视为成功，不重复 chmod——
    /// 已锁目录再 chmod 可能因 UF_IMMUTABLE / 授权失效返回 EPERM，之前会把「一键」整条流程打断。
    private func lockIPCCBundles(_ locked: Bool) throws {
        _ = try? Hotd0g.grant(Self.carrierBundlesDir)
        clearImmutableIfNeeded(Self.carrierBundlesDir)
        var st = stat()
        if locked {
            if stat(Self.carrierBundlesDir, &st) == 0, (st.st_mode & 0o222) == 0 {
                log.append("[ipcc] Carrier Bundles 已是只读（\(pathDiag(Self.carrierBundlesDir))），无需重复加锁")
                return
            }
            // 先建锁定标记（目录锁成 0555 后就写不进去了）
            let fd = open(Self.ipccBundleLockFlag, O_CREAT | O_WRONLY | O_TRUNC, 0o444)
            if fd >= 0 {
                close(fd)
                _ = chmod(Self.ipccBundleLockFlag, 0o444)
            }
            if chmod(Self.carrierBundlesDir, 0o555) != 0 {
                let firstErr = errno
                log.append("[ipcc] chmod 0555 失败（errno=\(firstErr)：\(String(cString: strerror(firstErr)))），清理标志并重新授权后重试；\(pathDiag(Self.carrierBundlesDir))")
                clearImmutableIfNeeded(Self.carrierBundlesDir)
                _ = try? Hotd0g.grant(Self.carrierBundlesDir)
                if chmod(Self.carrierBundlesDir, 0o555) != 0 {
                    let secondErr = errno
                    // 再读一次：如果实际上已经是只读，按已锁定处理（不让流程失败）
                    if stat(Self.carrierBundlesDir, &st) == 0, (st.st_mode & 0o222) == 0 {
                        log.append("[ipcc] chmod 返回错误但目录已是只读（\(pathDiag(Self.carrierBundlesDir))），按已锁定处理")
                        return
                    }
                    throw CarrierError.io("chmod 0555: " + String(cString: strerror(secondErr)) + "（\(pathDiag(Self.carrierBundlesDir))）")
                }
            }
            guard stat(Self.carrierBundlesDir, &st) == 0, (st.st_mode & 0o777) == 0o555 else {
                throw CarrierError.io("权限回读校验失败（当前 \(pathDiag(Self.carrierBundlesDir))）")
            }
            log.append("[ipcc] Carrier Bundles 已锁定 0555（防系统重刷 IPCC，省电配置保住）")
        } else {
            if chmod(Self.carrierBundlesDir, 0o755) != 0 {
                let firstErr = errno
                log.append("[ipcc] chmod 0755 失败（errno=\(firstErr)：\(String(cString: strerror(firstErr)))），清理标志并重新授权后重试；\(pathDiag(Self.carrierBundlesDir))")
                clearImmutableIfNeeded(Self.carrierBundlesDir)
                _ = try? Hotd0g.grant(Self.carrierBundlesDir)
                if chmod(Self.carrierBundlesDir, 0o755) != 0 {
                    throw CarrierError.io("chmod 0755: " + String(cString: strerror(errno)) + "（\(pathDiag(Self.carrierBundlesDir))）")
                }
            }
            _ = unlink(Self.ipccBundleLockFlag)
            guard stat(Self.carrierBundlesDir, &st) == 0, (st.st_mode & 0o777) == 0o755 else {
                throw CarrierError.io("权限回读校验失败（解锁后应为 0755，当前 \(pathDiag(Self.carrierBundlesDir))）")
            }
            log.append("[ipcc] Carrier Bundles 已解锁 0755")
        }
    }

    func setIPCCBundleLocked(_ locked: Bool) throws {
        try run(locked ? "ipcc-lock" : "ipcc-unlock") {
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            try self.lockIPCCBundles(locked)
            DispatchQueue.main.async {
                var st = self.ipccPrefs
                st.bundlesLocked = locked
                st.scanned = true
                self.ipccPrefs = st
            }
        }
    }

    /// 一键总入口：先写 5G Overlay（推荐设置），再做副卡省电（改写 IPCC + 锁 Carrier Bundles）。
    /// 两步互不依赖，顺序固定为「先 5G 后省电」：省电会把 Carrier Bundles 锁成 0555，
    /// 放在后面就不会影响 Overlay 的写入。
    struct OneClickSummary {
        var filesWritten = 0
        var ipccFiles = 0
        var ipccBumped = 0
        var ipccLocked = false
        var notes: [String] = []
    }

    func applyAllInOne(plmn: String) throws -> OneClickSummary {
        var summary = OneClickSummary()
        try run("one-click") {
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            // ① 5G：写推荐 Overlay
            let files = self.readOverlayFiles(plmn: plmn)
            guard !files.isEmpty else { throw CarrierError.noOverlayDir }
            let matched = files.filter { $0.matched }
            let targets = matched.isEmpty ? files : matched
            try self.applyFiles(targets, options: Self.recommendedOptions, plmn: plmn)
            summary.filesWritten = targets.count
            if matched.isEmpty {
                summary.notes.append("文件名没匹配 PLMN \(plmn)，已改用全部 overlay 文件")
            }
            let chosen = Set(targets.map { $0.name })
            DispatchQueue.main.async {
                self.status.files = files.map { var f = $0; f.selected = chosen.contains(f.name); return f }
            }
            // ② 副卡省电：改 IPCC 版本号 + 锁 Carrier Bundles（失败不影响 5G 结果）
            let prefs = self.scanIPCCPrefs()
            if prefs.isEmpty {
                summary.notes.append("没找到运营商配置，省电步骤已跳过")
                self.log.append("[一键] 没找到 com.apple.carrier_*.plist，跳过副卡省电")
            } else {
                var bumped = 0, skipped = 0
                for f in prefs {
                    guard f.version != nil, f.versionKey != nil else { skipped += 1; continue }
                    if f.version?.hasSuffix(Self.ipccSuffixMarker) == true { skipped += 1; continue }
                    do {
                        try self.bumpIPCCVersionFile(f, mode: "letter")
                        bumped += 1
                    } catch {
                        skipped += 1
                        self.log.append("[ipcc] 跳过 \(f.name)：\(error.localizedDescription)")
                    }
                }
                try self.lockIPCCBundles(true)
                summary.ipccFiles = prefs.count
                summary.ipccBumped = bumped
                summary.ipccLocked = true
                if skipped > 0 { summary.notes.append("省电跳过 \(skipped) 份已改过/无版本号的配置") }
                let scanned = self.scanIPCCPrefs()
                DispatchQueue.main.async {
                    var st = IPCCPrefsStatus()
                    st.files = scanned
                    st.bundlesLocked = true
                    st.scanned = true
                    self.ipccPrefs = st
                }
            }
            self.log.append("[一键] 完成：Overlay 写入 \(summary.filesWritten) 个，副卡省电改写 \(summary.ipccBumped)/\(summary.ipccFiles) 份\(summary.ipccLocked ? "并锁定 0555" : "")")
        }
        return summary
    }

    /// 一键副卡省电：扫描运营商配置 → 未改写的追加英文版本号 → 锁定 Carrier Bundles。
    /// （主卡无服务时在高级选项里改用「追加数字」。）
    func applyIPCCPowerSave() throws {
        try run("ipcc-powersave") {
            _ = try? Hotd0g.grant(Self.carrierBundlesDir)
            let files = self.scanIPCCPrefs()
            guard !files.isEmpty else {
                throw CarrierError.io("没找到运营商配置（com.apple.carrier_*.plist）—— 本机可能只有单卡或结构不同")
            }
            var bumped = 0, skipped = 0
            for f in files {
                guard f.version != nil, f.versionKey != nil else { skipped += 1; continue }
                if f.version?.hasSuffix(Self.ipccSuffixMarker) == true { skipped += 1; continue } // 已改写过
                do {
                    try self.bumpIPCCVersionFile(f, mode: "letter")
                    bumped += 1
                } catch {
                    self.log.append("[ipcc] 跳过 \(f.name)：\(error.localizedDescription)")
                    skipped += 1
                }
            }
            try self.lockIPCCBundles(true)
            let scanned = self.scanIPCCPrefs()
            DispatchQueue.main.async {
                var st = IPCCPrefsStatus()
                st.files = scanned
                st.bundlesLocked = true
                st.scanned = true
                self.ipccPrefs = st
            }
            self.log.append("[ipcc] 一键省电完成：改写 \(bumped) 份、跳过 \(skipped) 份，Carrier Bundles 已锁定 0555 → 重启手机生效")
        }
    }
}
