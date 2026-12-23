// SPDX-License-Identifier: GPL-3.0-only
//
//  AdLockStore.swift
//  开屏广告缓存精准锁死（机制逆向自 Erosion，GPL-3.0）：
//  扫描 App 数据容器 / AppGroup 容器 → 按特征表命中广告目录与配置 →
//  清空 + 只读锁死（目录 0555 / 文件 0444）+ 防重建哨兵文件 →
//  广告 SDK 冷启动时既无缓存可读、也无法重新写入，开屏广告即被跳过。
//
//  与 Erosion 的差异：哨兵文件名 .nightcat_adlock；白名单按 bundleID；
//  已知锁死会闪退的目标默认「只清空不锁」。

import Foundation
import Darwin
import UIKit

struct AdHit: Identifiable {
    let id: String                     // containerID|relPath
    let label: String
    let containerKind: String          // "App" / "AppGroup"
    let containerID: String            // bundleID 或 group ID
    let containerName: String
    let containerPath: String
    let relativePath: String
    let rule: AdRule
    var exists: Bool = false
    var locked: Bool = false
    var mode: String = "-"
    var sizeBytes: Int64 = 0
    var error: String?
}

@MainActor
final class AdLockStore: ObservableObject {
    static let shared = AdLockStore()

    // MARK: - 崩溃定位追踪（写入 App 沙盒，崩溃后下次启动复制到剪贴板，便于无堆栈定位）
    private static let tracePath: String = {
        let dir = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first ?? NSTemporaryDirectory()
        return (dir as NSString).appendingPathComponent("adlock-trace.log")
    }()
    private static func trace(_ s: String) {
        let line = "\(s)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fd = tracePath.withCString { open($0, O_CREAT | O_WRONLY | O_APPEND, 0o644) }
        guard fd >= 0 else { return }
        data.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress, data.count) }
        fsync(fd)
        close(fd)
    }
    private static func resetTrace() { _ = unlink(tracePath) }
    private static func readTrace() -> String? { try? String(contentsOfFile: tracePath, encoding: .utf8) }

    private static let whitelistKey = "nightcat.adBlocker.whitelistBundles.v1"
    private static let lockedKey = "nightcat.adBlocker.lockedTargets.v1"
    private static let lockedRecordsKey = "nightcat.adBlocker.lockedRecords.v2"
    private static let riskyUnlockKey = "nightcat.adBlocker.lockRisky.v1"

    /// 持久化的锁死记录：只存 id 不够 —— App 重启 / 重扫后 hits 是空的，
    /// 必须自己带上 containerPath + relativePath 才能无条件恢复读写权限。
    private struct LockedRecord: Codable {
        var id: String
        var containerPath: String
        var relativePath: String
        var isConfig: Bool
    }

    @Published private(set) var hits: [AdHit] = []
    @Published private(set) var lockedCount = 0
    @Published private(set) var busy = false
    @Published private(set) var escapeUsable = false
    @Published private(set) var scannedContainers = 0
    @Published private(set) var lastScanError: String?
    @Published private(set) var progressText = ""
    @Published private(set) var customPaths: [String] = []
    private static let customPathsKey = "nightcat.adBlocker.customPaths.v1"
    @Published var lockRiskyTargets = UserDefaults.standard.bool(forKey: AdLockStore.riskyUnlockKey) {
        didSet { UserDefaults.standard.set(lockRiskyTargets, forKey: Self.riskyUnlockKey) }
    }

    private let log: LogStore

    init(log: LogStore = .shared) {
        self.log = log
        customPaths = UserDefaults.standard.stringArray(forKey: AdLockStore.customPathsKey) ?? []
        if let d = UserDefaults.standard.data(forKey: AdLockStore.lockedRecordsKey),
           let r = try? JSONDecoder().decode([LockedRecord].self, from: d) {
            lockedCount = r.count
        }
        // 上次扫描若崩溃，把崩溃前的分步 trace 复制到剪贴板（诊断用），随后清除。
        if let t = Self.readTrace(), !t.isEmpty {
            UIPasteboard.general.string = "NC-ADLOCK-TRACE\n" + t
            log.append("[trace] 上次扫描崩溃前日志已复制到剪贴板（\(t.count) 字符），请点「复制全部日志」或直接粘贴")
            Self.resetTrace()
        }
    }

    // MARK: - 自定义路径

    func addCustomPath(_ raw: String) {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("/var/") { p = "/private" + p }
        guard p.hasPrefix("/private/var/mobile/"), !p.contains(".."), !p.hasSuffix("/") else {
            log.append("[adlock] 自定义路径无效（需 /private/var/mobile/ 下的绝对路径）：\(raw)")
            return
        }
        var set = Set(customPaths); set.insert(p)
        customPaths = Set(customPaths).union([p]).sorted()
        UserDefaults.standard.set(customPaths, forKey: Self.customPathsKey)
        log.append("[adlock] 已添加自定义路径：\(p)（下次扫描生效）")
    }

    func removeCustomPath(_ path: String) {
        customPaths.removeAll { $0 == path }
        UserDefaults.standard.set(customPaths, forKey: Self.customPathsKey)
        hits.removeAll { $0.containerKind == "自定义" && $0.containerPath + "/" + $0.relativePath == path }
    }

    // MARK: - 白名单 / 锁定记录

    var whitelistedBundles: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.whitelistKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.whitelistKey) }
    }

    private var lockedTargets: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.lockedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.lockedKey) }
    }

    private var lockedRecords: [LockedRecord] {
        get {
            guard let d = UserDefaults.standard.data(forKey: Self.lockedRecordsKey),
                  let r = try? JSONDecoder().decode([LockedRecord].self, from: d) else { return [] }
            return r
        }
        set {
            UserDefaults.standard.set((try? JSONEncoder().encode(newValue)) ?? Data(), forKey: Self.lockedRecordsKey)
            lockedCount = newValue.count
        }
    }

    private func addLockedRecord(_ rec: LockedRecord) {
        var r = lockedRecords
        r.removeAll { $0.id == rec.id }
        r.append(rec)
        lockedRecords = r
        var t = lockedTargets
        t.insert(rec.id)
        lockedTargets = t
    }

    private func removeLockedRecord(id: String) {
        var r = lockedRecords
        r.removeAll { $0.id == id }
        lockedRecords = r
        var t = lockedTargets
        t.remove(id)
        lockedTargets = t
    }

    // MARK: - 扫描

    /// 扫描引擎：直接枚举 /var/mobile 下的数据容器与 AppGroup 容器目录，
    /// 逐容器用 hotd0g 通道获取权限后按 AdRules 特征表检查。
    /// 不再依赖 LaunchServices csstore 解码（那个引擎对大库易超时/漏 App），
    /// 全部已安装 App 的容器都会被扫到。
    func scan() {
        guard !busy else { return }
        busy = true
        lastScanError = nil
        progressText = "枚举容器目录…"
        Self.resetTrace()
        Self.trace("S: scan() called")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            Self.trace("S: bg start")
            var hits: [AdHit] = []
            var containers = 0
            var usable = false
            var skipped = 0
            var scanError: String?

            do {
                // 显示名映射（仅用已缓存的 LS 数据，失败不影响扫描）。
                var names: [String: String] = [:]
                if let database = try? GXLaunchServicesDatabase.applications(false) as? [String: [AnyHashable: Any]] {
                    for (bundleID, record) in database {
                        if let n = record["name"] as? String { names[bundleID] = n }
                    }
                }
                Self.trace("S: applications done names=\(names.count)")

                let roots: [(String, String)] = [
                    ("/private/var/mobile/Containers/Data/Application", "App"),
                    ("/private/var/mobile/Containers/Shared/AppGroup", "AppGroup"),
                ]
                for (root, kind) in roots {
                    // 父目录一次授权：hotd0g grant 是进程级沙盒扩展，覆盖整棵
                    // 子树 —— 300 个容器只授权 1 次，不再逐容器空转。
                    Self.trace("S: acquire begin \(root)")
                    let parentLease = GXCustomizationAccess.acquirePath(root)
                    Self.trace("S: acquire lease=\(parentLease)")
                    let parentGranted = parentLease >= 0
                    if parentLease > 0 { defer { worse_query_release(parentLease) } }
                    let entries = Self.listDir(root)
                    Self.trace("S: listDir n=\(entries.count)")
                    for uuid in entries {
                        let path = root + "/" + uuid
                        // 容器身份来自 metadata plist（MCContainerBundleID）。
                        Self.trace("S: cont \(containers + 1) \(uuid)")
                        let id = Self.containerIdentity(path) ?? uuid
                        let name = kind == "AppGroup" ? (names[id] ?? id) : (names[id] ?? id)
                        containers += 1
                        if containers % 20 == 0 {
                            self.progressText = "已扫描 \(containers) 个容器…"
                        }
                        Self.trace("S: scanContainer \(containers) id=\(id)")
                        self.scanContainer(path: path, kind: kind, id: id, name: name,
                                           into: &hits, usable: &usable, skipped: &skipped,
                                           parentGranted: parentGranted)
                    }
                }
            } catch {
                scanError = error.localizedDescription
            }

            // 自定义路径：逐个检查（父目录授权 + lstat）
            for cp in self.customPaths {
                let slash = cp.range(of: "/", options: .backwards)
                guard let slash else { continue }
                let parent = String(cp[..<slash.lowerBound])
                let leaf = String(cp[slash.upperBound...])
                let lease = GXCustomizationAccess.acquirePath(parent)
                guard lease >= 0 else {
                    self.log.append("[adlock] 自定义路径无权限：\(cp)")
                    continue
                }
                worse_query_release(lease)  // hotd0g 进程级授权保持有效，worse_query handle 直接释放
                var cst = stat()
                guard lstat(cp, &cst) == 0 else { continue }
                let rule = AdRule(id: "custom-\(cp)", label: "自定义 (\(leaf))",
                                  relativePath: leaf, kind: (cst.st_mode & S_IFMT) == S_IFDIR ? .directory : .jsonConfig,
                                  risky: false)
                var hit = self.makeHit(rule: rule, containerKind: "自定义",
                                       containerID: "custom", containerName: "自定义路径",
                                       containerPath: parent)
                self.fill(&hit, at: cp, st: cst)
                hits.append(hit)
            }

            DispatchQueue.main.async {
                self.hits = hits.sorted { ($0.containerName, $0.relativePath) < ($1.containerName, $1.relativePath) }
                self.scannedContainers = containers
                self.escapeUsable = usable
                self.busy = false
                self.progressText = ""
                self.log.append("[adlock] 扫描完成：\(containers) 个容器（\(skipped) 个无权限跳过），命中 \(hits.count) 项")
                if let scanError { self.lastScanError = scanError }
            }
        }
    }

    // MARK: - 诊断：列出目标 App 的缓存目录结构（用来补规则）

    private static let diagnoseSections: [(sub: String, maxDepth: Int, budget: Int)] = [
        ("Documents", 2, 40),
        ("Library/Caches", 2, 40),
        ("Library/Application Support", 1, 20),
        ("tmp", 1, 15),
    ]
    @Published private(set) var diagnoseText = ""

    /// 只读诊断：枚举全部 App 容器（跳过系统应用），列出 Documents / Library/Caches /
    /// Library/Application Support / tmp 的浅层目录与文件，结果放进 diagnoseText 供复制回传。
    func diagnoseWatchApps() {
        guard !busy else { return }
        busy = true
        progressText = "诊断全部 App 缓存目录…"
        Self.resetTrace()
        Self.trace("D: diagnose() called")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            Self.trace("D: bg start")
            var out = "NC-ADLOCK-DIAG-BEGIN\n"
            var names: [String: String] = [:]
            var containerToBundle: [String: String] = [:]
            if let database = try? GXLaunchServicesDatabase.applications(false) as? [String: [AnyHashable: Any]] {
                for (bundleID, record) in database {
                    if let n = record["name"] as? String { names[bundleID] = n }
                    if let c = record["container"] as? String { containerToBundle[c] = bundleID }
                }
            }
            Self.trace("D: applications done names=\(names.count) containers=\(containerToBundle.count)")
            let root = "/private/var/mobile/Containers/Data/Application"
            Self.trace("D: acquire begin \(root)")
            let lease = GXCustomizationAccess.acquirePath(root)
            Self.trace("D: acquire lease=\(lease)")
            if lease < 0 {
                out += "acquirePath failed \(lease)\nNC-ADLOCK-DIAG-END"
            } else {
                defer { worse_query_release(lease) }
                let _uuids = Self.listDir(root)
                Self.trace("D: listDir n=\(_uuids.count)")
                for uuid in _uuids {
                    let path = root + "/" + uuid
                    Self.trace("D: cont \(uuid)")
                    // 身份解析：优先 LaunchServices 反查（container→bundleID），
                    // 其次 metadata plist（iOS 27 已不可靠），最后 UUID 兜底。
                    let id = containerToBundle[path] ?? Self.containerIdentity(path) ?? uuid
                    let name = names[id] ?? ""
                    // 跳过系统应用与保护名单，其余全部诊断（补开屏广告规则）
                    if id.hasPrefix("com.apple.") { continue }
                    if AdRules.protectedIdentifiers.contains(id) { continue }
                    out += "APP \(name) \(id) \(uuid)\n"
                    for (sub, maxDepth, budget) in Self.diagnoseSections {
                        out += "  [\(sub)]\n"
                        var subBudget = budget
                        Self.listTree(path + "/" + sub, depth: 1, maxDepth: maxDepth,
                                      indent: "    ", into: &out, budget: &subBudget)
                    }
                }
                out += "NC-ADLOCK-DIAG-END"
            }
            DispatchQueue.main.async {
                self.diagnoseText = out
                self.busy = false
                self.progressText = ""
                self.log.append("[adlock] 诊断完成：\(out.count) 字符（点「复制诊断结果」发给夜猫）")
            }
        }
    }

    private static func listTree(_ dir: String, depth: Int, maxDepth: Int, indent: String,
                                 into out: inout String, budget: inout Int) {
        guard depth <= maxDepth, budget > 0 else { return }
        var names = listEntries(dir)
        names.sort()
        for n in names {
            guard budget > 0 else { return }
            if n.hasPrefix(".") { continue }
            if AdRules.neverTouchNames.contains(n.lowercased()) { continue }
            let full = dir + "/" + n
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            budget -= 1
            let mode = String(st.st_mode & 0o777, radix: 8)
            if (st.st_mode & S_IFMT) == S_IFDIR {
                out += "\(indent)d \(n)/ [\(mode)]\n"
                if depth < maxDepth {
                    listTree(full, depth: depth + 1, maxDepth: maxDepth, indent: indent + "  ", into: &out, budget: &budget)
                }
            } else {
                out += "\(indent)f \(n) \(st.st_size)B [\(mode)]\n"
            }
        }
    }

    /// 目录 + 文件全部条目名（泛匹配浅扫用）
    private static func listEntries(_ dir: String) -> [String] {
        guard let dh = opendir(dir) else { return [] }
        defer { closedir(dh) }
        var out: [String] = []
        while let entry = readdir(dh) {
            let len = Int(entry.pointee.d_namlen)
            if len <= 0 || len > 1023 { continue }   // 严格上界，杜绝 withMemoryRebound 越界崩溃
            var name = ""
            withUnsafePointer(to: &entry.pointee.d_name) { p in
                p.withMemoryRebound(to: CChar.self, capacity: len) { c in
                    name = String(cString: c)
                }
            }
            if name.isEmpty || name == "." || name == ".." { continue }
            out.append(name)
        }
        return out
    }

    /// Erosion 泛匹配浅扫：目录/文件名按 SDK 名表与 token 启发式分类
    private static func genericWalk(_ dir: String, depth: Int, maxDepth: Int,
                                    _ body: (_ full: String, _ name: String, _ isDir: Bool) -> Void) {
        guard depth <= maxDepth else { return }
        Self.trace("GW> d\(depth) \(dir)")
        let entries = listEntries(dir)
        Self.trace("GW< d\(depth) n=\(entries.count)")
        for name in entries {
            guard !name.hasPrefix(".") else { continue }
            if AdRules.neverTouchNames.contains(name.lowercased()) { continue }
            let full = dir + "/" + name
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            Self.trace("GWi d\(depth) \(String(name.prefix(60)))")
            if (st.st_mode & S_IFMT) == S_IFDIR {
                body(full, name, true)
                // 参考 LockIPCC：不递归进入子目录，只做浅层(顶层)分类。
                // 深递归遍历 App 内置/离线包等巨/深目录会崩（实测 com.infzm 的 built-in-release 目录）。
            } else {
                body(full, name, false)
            }
        }
    }

    private static func listDir(_ dir: String) -> [String] {
        guard let dh = opendir(dir) else { return [] }
        defer { closedir(dh) }
        var out: [String] = []
        while let entry = readdir(dh) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            if lstat(dir + "/" + name, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
                out.append(name)
            }
        }
        return out
    }

    /// 读取容器 metadata plist 的 MCContainerBundleID（App 数据容器 = bundleID，
    /// AppGroup 容器 = group ID）。读不到就返回 nil（用 UUID 兜底）。
    private static func containerIdentity(_ container: String) -> String? {
        // 用 xattr 读取容器身份（与 ObjC GXContainerIdentity 同源），避免对 300 个
        // App 的 metadata.plist 逐个 PropertyListSerialization —— 后者遇到个别畸形
        // plist 可能在解析器内部崩溃，这正是诊断/扫描必崩、而 AppPicker/resolveApp
        // 不崩的原因（它们走 csstore / xattr，不解析 metadata.plist）。
        let keys = ["com.apple.containermanager.identity", "com.apple.containermanager.identifier"]
        for key in keys {
            var buf = [UInt8](repeating: 0, count: 4096)
            let len = container.withCString { cp in
                key.withCString { kp in
                    getxattr(cp, kp, &buf, 4095, 0, XATTR_NOFOLLOW)
                }
            }
            if len <= 0 { continue }
            guard let text = String(bytes: buf[0..<len], encoding: .utf8), !text.isEmpty else { continue }
            for rawLine in text.split(separator: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("identifier:") {
                    return String(line.dropFirst("identifier:".count)).trimmingCharacters(in: .whitespaces)
                }
            }
            if key.hasSuffix(".identifier") {
                let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !v.isEmpty { return v }
            }
        }
        return nil
    }

    private func scanContainer(path: String, kind: String, id: String, name: String,
                               into hits: inout [AdHit], usable: inout Bool, skipped: inout Int,
                               parentGranted: Bool = false) {
        // 容器保护：自身 / 系统 / 代理 VPN 工具共享组（照搬 Erosion）
        if AdRules.shouldSkipContainer(identifier: id, isAppGroup: kind == "AppGroup",
                                       selfBundlePrefix: "com.nightcat.kit") {
            skipped += 1
            return
        }
        Self.trace("SC \(id) enter")
        var lease: Int64 = -1
        if !parentGranted {
            lease = GXCustomizationAccess.acquirePath(path)
            guard lease >= 0 else {
                skipped += 1
                return
            }
            if lease > 0 { defer { worse_query_release(lease) } }
        }
        usable = true

        var seen = Set<String>()
        func addHit(_ rule: AdRule) {
            guard seen.insert(rule.relativePath).inserted else { return }
            let full = path + "/" + rule.relativePath
            var st = stat()
            guard lstat(full, &st) == 0 else { return }  // 只报磁盘上真实存在的
            var hit = self.makeHit(rule: rule, containerKind: kind, containerID: id,
                                   containerName: name, containerPath: path)
            Self.trace("SC \(id) hit \(rule.relativePath)")
            self.fill(&hit, at: full, st: st)
            Self.trace("SC \(id) sized \(rule.relativePath)=\(hit.sizeBytes)")
            hits.append(hit)
        }

        // —— 第 1 层：per-app 精确表（kind 按磁盘类型推断）——
        for entry in AdRules.perAppPaths[id.lowercased()] ?? [] {
            let full = path + "/" + entry.relativePath
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            let k: AdRule.Kind = isDir ? .directory
                : (((entry.relativePath as NSString).pathExtension.lowercased() == "json") ? .jsonConfig : .plistConfig)
            addHit(AdRule(id: "app-\(id)|\(entry.relativePath)", label: entry.label,
                          relativePath: entry.relativePath, kind: k, risky: entry.risky))
        }

        // —— 第 2 层：Erosion 泛匹配浅扫 ——
        let maxDepth = kind == "AppGroup" ? AdRules.appGroupScanMaxDepth : AdRules.shallowScanMaxDepth
        let walkRoots: [String] = kind == "AppGroup"
            ? [path]
            : AdRules.shallowScanRoots.map { path + "/" + $0 }
        Self.trace("SC \(id) genwalk begin")
        for root in walkRoots {
            Self.genericWalk(root, depth: 1, maxDepth: maxDepth) { full, name, isDir in
                let rel = full.hasPrefix(path + "/") ? String(full.dropFirst(path.count + 1)) : name
                Self.trace("SC rel \(String(rel.prefix(80))) dir=\(isDir)")
                if isDir {
                    if let label = AdRules.classifyDirectory(name: name) {
                        Self.trace("SC dirhit \(String(name.prefix(40)))")
                        addHit(AdRule(id: "gen-\(id)|\(rel)", label: label,
                                      relativePath: rel, kind: .directory, risky: false))
                    }
                } else if let label = AdRules.classifyConfigFile(name: name) {
                    Self.trace("SC filehit \(String(name.prefix(40)))")
                    let ext = (name as NSString).pathExtension.lowercased()
                    addHit(AdRule(id: "gen-\(id)|\(rel)", label: label,
                                  relativePath: rel,
                                  kind: ext == "json" ? .jsonConfig : .plistConfig,
                                  risky: false))
                }
            }
        }
        Self.trace("SC \(id) genwalk end")

        // —— 第 3 层：旧精确表 + 通用配置文件名兜底（addHit 幂等去重）——
        for rule in AdRules.all {
            addHit(rule)
        }
        for (configName, format) in AdRules.genericConfigNames {
            for base in ["Library/Caches", "Documents"] {
                addHit(AdRule(id: "generic-\(configName)", label: "通用开屏配置 (\(configName))",
                              relativePath: base + "/" + configName, kind: format, risky: false))
            }
        }
        Self.trace("SC \(id) done")
    }

    private func makeHit(rule: AdRule, containerKind: String, containerID: String,
                         containerName: String, containerPath: String) -> AdHit {
        AdHit(id: "\(containerID)|\(rule.relativePath)", label: rule.label,
              containerKind: containerKind, containerID: containerID, containerName: containerName,
              containerPath: containerPath, relativePath: rule.relativePath, rule: rule)
    }

    private func fill(_ hit: inout AdHit, at path: String, st: stat) {
        hit.exists = true
        hit.mode = Self.modeText(st.st_mode)
        let locked = (st.st_mode & 0o777) == (hit.rule.isConfig ? 0o444 : 0o555)
        hit.locked = locked
        let ftype = st.st_mode & S_IFMT
        if ftype == S_IFREG || ftype == S_IFLNK {
            // 符号链接不再用 directorySize 跟随目标目录（可能指向深树/巨树/环 → 爆栈）
            hit.sizeBytes = Int64(st.st_size)
        } else {
            hit.sizeBytes = Self.directorySize(path)
        }
    }

    // MARK: - 锁死 / 恢复

    func lock(_ hit: AdHit) {
        run { _ = self.perform(hit, lock: true) }
    }

    /// 仅清空内容，不锁权限、不写哨兵（高风险目标的默认动作）。
    func clear(_ hit: AdHit) {
        run { _ = self.perform(hit, lock: false, clearOnly: true) }
    }

    func restore(_ hit: AdHit) {
        run { _ = self.perform(hit, lock: false) }
    }

    /// Lock All：锁死全部命中（白名单 bundleID 跳过；闪退风险目标按开关）。
    func lockAll() {
        run {
            let whitelist = self.whitelistedBundles
            var done = 0, skipped = 0
            for hit in self.hits where hit.exists {
                if whitelist.contains(hit.containerID) { skipped += 1; continue }
                if hit.rule.risky && !self.lockRiskyTargets { skipped += 1; continue }
                if self.perform(hit, lock: true) { done += 1 }
            }
            self.log.append("[adlock] 全部锁死完成：锁定 \(done) 项，跳过 \(skipped) 项（白名单/风险目标）")
        }
    }

    /// 恢复全部：以持久化的锁死记录为准（App 重启 / 重扫 / hits 为空也能恢复），
    /// 再兜底本次扫描里磁盘仍是 0555/0444 的命中项。
    func restoreAll() {
        run {
            var done = 0, failed = 0
            var handled = Set<String>()
            var hitById: [String: AdHit] = [:]
            for h in self.hits where hitById[h.id] == nil { hitById[h.id] = h }

            // ① 持久化记录（含 containerPath / relativePath / isConfig）
            for rec in self.lockedRecords {
                handled.insert(rec.id)
                if let hit = hitById[rec.id], hit.containerPath == rec.containerPath {
                    if self.perform(hit, lock: false) { done += 1 } else { failed += 1 }
                } else {
                    do {
                        try self.restoreTarget(containerPath: rec.containerPath, relativePath: rec.relativePath,
                                               isConfig: rec.isConfig, label: rec.id, id: rec.id)
                        done += 1
                    } catch {
                        failed += 1
                        self.log.append("[adlock] 恢复失败 \(rec.relativePath)：\(error.localizedDescription)")
                    }
                }
            }

            // ② 旧版 v1 只存了 id 的锁定记录：靠本次扫描的 hits 定位
            let legacy = self.lockedTargets.subtracting(handled)
            for id in legacy {
                handled.insert(id)
                if let hit = hitById[id] {
                    if self.perform(hit, lock: false) { done += 1 } else { failed += 1 }
                } else {
                    failed += 1
                    self.log.append("[adlock] 旧锁定记录找不到对应容器（先重新扫描一次再恢复）：\(id)")
                }
            }

            // ③ 磁盘上还是锁死态、但没有任何记录的命中项
            for hit in self.hits where !handled.contains(hit.id) && hit.exists && hit.locked {
                if self.perform(hit, lock: false) { done += 1 } else { failed += 1 }
            }

            if done + failed == 0 {
                self.log.append("[adlock] 恢复全部：没有已锁死的目标（当前记录 \(self.lockedCount) 条）")
            } else {
                let tail = failed > 0 ? "，失败 \(failed) 项（原因见上方 [adlock] 行）" : ""
                self.log.append("[adlock] 恢复全部读写权限：成功 \(done) 项\(tail)")
            }
        }
    }

    private func run(_ body: @escaping () -> Void) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            body()
            DispatchQueue.main.async { self?.busy = false; self?.refreshStates() }
        }
    }

    /// 解除单个目标的只读锁：目录 → 删哨兵并恢复 0755；配置 → 恢复 0644。
    /// 目标已被 App 删除（ENOENT）视为已恢复；成功后移除锁定记录。
    private func restoreTarget(containerPath: String, relativePath: String, isConfig: Bool,
                               label: String, id: String) throws {
        let lease = GXCustomizationAccess.acquirePath(containerPath)
        guard lease >= 0 else { throw AdLockError.io("容器无权限（\(containerPath)）") }
        defer { worse_query_release(lease) }
        let full = containerPath + "/" + relativePath
        var st = stat()
        if lstat(full, &st) != 0 && errno == ENOENT {
            removeLockedRecord(id: id)
            log.append("[adlock] \(label)：磁盘上已不存在（App 更新/重装或已删除），记录已清除")
            return
        }
        if isConfig {
            if chmod(full, 0o644) != 0 && errno != ENOENT {
                throw AdLockError.io("chmod 0644: " + String(cString: strerror(errno)))
            }
        } else {
            // 先找回目录写位，再删防重建哨兵，最后确认 0755
            _ = chmod(full, 0o755)
            unlink(full + "/" + AdRules.sentinelName)
            if chmod(full, 0o755) != 0 && errno != ENOENT {
                throw AdLockError.io("chmod 0755: " + String(cString: strerror(errno)))
            }
        }
        var after = stat()
        if lstat(full, &after) == 0 {
            let perms = after.st_mode & 0o777
            let want: mode_t = isConfig ? 0o644 : 0o755
            guard perms == want else {
                throw AdLockError.io("回读权限 \(String(perms, radix: 8)) ≠ \(String(want, radix: 8))")
            }
        }
        removeLockedRecord(id: id)
        log.append("[adlock] 已恢复读写：\(label) → \(relativePath)")
    }

    @discardableResult
    private func perform(_ hit: AdHit, lock: Bool, clearOnly: Bool = false) -> Bool {
        if !lock && !clearOnly {
            do {
                try restoreTarget(containerPath: hit.containerPath, relativePath: hit.relativePath,
                                  isConfig: hit.rule.isConfig, label: hit.label, id: hit.id)
                return true
            } catch {
                log.append("[adlock] 恢复失败 \(hit.label)：\(error.localizedDescription)")
                return false
            }
        }
        let lease = GXCustomizationAccess.acquirePath(hit.containerPath)
        guard lease >= 0 else {
            log.append("[adlock] \(hit.label)：容器无权限")
            return false
        }
        defer { worse_query_release(lease) }
        let full = hit.containerPath + "/" + hit.relativePath
        do {
            if clearOnly {
                guard !hit.rule.isConfig else { return true }
                try Self.wipeDirectory(full, depth: 0)
                log.append("[adlock] 已清空（未锁）\(hit.containerName) → \(hit.relativePath)")
            } else {
                if hit.rule.isConfig {
                    try Self.lockConfigFile(full)
                } else {
                    try Self.lockDirectory(full)
                }
                addLockedRecord(LockedRecord(id: hit.id, containerPath: hit.containerPath,
                                             relativePath: hit.relativePath, isConfig: hit.rule.isConfig))
                log.append("[adlock] 已锁死 \(hit.containerName) → \(hit.relativePath)")
            }
            return true
        } catch {
            log.append("[adlock] 失败 \(hit.label)：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - POSIX 原语

    private static func lockDirectory(_ path: String) throws {
        // 1. 清空目录内容（递归，深度有限）
        try wipeDirectory(path, depth: 0)
        // 2. 写防重建哨兵
        let sentinel = path + "/" + AdRules.sentinelName
        let fd = open(sentinel, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, 0o444)
        guard fd >= 0 else { throw Self.io("open sentinel") }
        let text = "splash ad cache locked by NightCatKit"
        Data(text.utf8).withUnsafeBytes { raw in
            _ = write(fd, raw.baseAddress, raw.count)
        }
        close(fd)
        // 3. 锁文件 + 锁目录
        chmod(sentinel, 0o444)
        guard chmod(path, 0o555) == 0 else { throw Self.io("chmod 0555") }
        // 4. 权限回读校验
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & 0o777) == 0o555 else {
            throw AdLockError.modeMismatch
        }
    }

    private static func lockConfigFile(_ path: String) throws {
        let fd = open(path, O_WRONLY | O_TRUNC | O_CLOEXEC)
        guard fd >= 0 else { throw Self.io("truncate") }
        close(fd)
        guard chmod(path, 0o444) == 0 else { throw Self.io("chmod 0444") }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & 0o777) == 0o444, st.st_size == 0 else {
            throw AdLockError.modeMismatch
        }
    }

    private static func wipeDirectory(_ path: String, depth: Int) throws {
        guard depth < 6 else { return }
        guard let dh = opendir(path) else { throw Self.io("opendir") }
        defer { closedir(dh) }
        while let entry = readdir(dh) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." || name == AdRules.sentinelName { continue }
            let full = path + "/" + name
            var st = stat()
            if lstat(full, &st) != 0 { continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                // 目录先解锁再清
                chmod(full, 0o755)
                try wipeDirectory(full, depth: depth + 1)
                rmdir(full)
            } else {
                chmod(full, 0o644)
                unlink(full)
            }
        }
    }

    private static func removeSentinel(_ dir: String) {
        var st = stat()
        guard lstat(dir, &st) == 0 else { return }
        chmod(dir, 0o755)
        unlink(dir + "/" + AdRules.sentinelName)
    }

    private static func unlockPath(_ path: String, isDir: Bool) throws {
        guard chmod(path, isDir ? 0o755 : 0o644) == 0 else { throw Self.io("chmod restore") }
        var st = stat()
        guard lstat(path, &st) == 0 else { throw Self.io("lstat after restore") }
    }

    private static func directorySize(_ path: String, _ depth: Int = 0) -> Int64 {
        guard depth < 40 else { return 0 }   // 防深层目录递归爆栈
        var total: Int64 = 0
        guard let dh = opendir(path) else { return 0 }
        defer { closedir(dh) }
        var seen = 0
        while let entry = readdir(dh) {
            seen += 1
            if seen > 20000 { break }        // 防超多条目卡死
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            if lstat(path + "/" + name, &st) == 0 {
                let ft = st.st_mode & S_IFMT
                if ft == S_IFDIR {
                    total += directorySize(path + "/" + name, depth + 1)
                } else if ft != S_IFLNK {
                    total += Int64(st.st_size)
                }
            }
        }
        return total
    }

    private static func modeText(_ mode: mode_t) -> String {
        let perms = mode & 0o777
        let kind: String
        switch mode & S_IFMT {
        case S_IFDIR: kind = "d"
        case S_IFREG: kind = "-"
        case S_IFLNK: kind = "l"
        default: kind = "?"
        }
        return kind + String(perms, radix: 8)
    }

    private static func io(_ what: String) -> AdLockError {
        .io("\(what): \(String(cString: strerror(errno)))")
    }

    private func refreshStates() {
        var updated = hits
        for i in updated.indices {
            guard updated[i].exists else { continue }
            let lease = GXCustomizationAccess.acquirePath(updated[i].containerPath)
            guard lease >= 0 else { continue }
            defer { worse_query_release(lease) }
            var st = stat()
            let full = updated[i].containerPath + "/" + updated[i].relativePath
            if lstat(full, &st) == 0 {
                fill(&updated[i], at: full, st: st)
            } else {
                updated[i].exists = false
            }
        }
        hits = updated
    }
}

enum AdLockError: LocalizedError {
    case modeMismatch
    case io(String)

    var errorDescription: String? {
        switch self {
        case .modeMismatch: return "权限回读校验不一致"
        case .io(let what): return what
        }
    }
}
