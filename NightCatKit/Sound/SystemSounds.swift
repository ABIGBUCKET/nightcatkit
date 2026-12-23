// SPDX-License-Identifier: GPL-3.0-only
//
//  SystemSounds.swift
//  提示音全系统扩充：
//  1) AppCatalog：LaunchServices 枚举全部已装 App，供提示音模块选目标。
//  2) RingtonesModel：用户铃声库 /var/mobile/Media/Ringtones（数据卷，
//     worse_query 可逃逸）。导入音频 → AAC(.m4r) 写入，电话/短信铃声列表
//     全系统自动出现该文件（设置→声音→铃声），删除即移除。
//     /System/Library/Audio/UISounds 在密封系统卷上，不可写——替换内置
//     UI 音效需要越狱，本模块不尝试。

import SwiftUI
import AVFAudio

// MARK: - App 目录

@MainActor
final class AppCatalog: ObservableObject {
    @Published private(set) var apps: [LaunchArtworkApp] = []
    @Published private(set) var state: AppState = .idle

    enum AppState: Equatable {
        case idle, scanning
        case ready(count: Int)
        case failed(String)
    }

    /// 只列有数据容器的第三方 App；排除自身与 Apple 系统 App。
    func scan() {
        if case .scanning = state { return }
        state = .scanning
        DispatchQueue.global(qos: .userInitiated).async {
            let database = GXLaunchServicesDatabase.applications(true)
            var found: [LaunchArtworkApp] = []
            let own = Bundle.main.bundleIdentifier ?? ""
            for (bundleID, info) in database {
                guard bundleID != own,
                      !bundleID.hasPrefix("com.apple."),
                      SoundApps.validIdentifier(bundleID),
                      info["container"] != nil else { continue }
                let name = (info["name"] as? String) ?? bundleID
                found.append(LaunchArtworkApp(id: bundleID, name: name))
            }
            found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async {
                self.apps = found
                self.state = .ready(count: found.count)
                LogStore.shared.append("[sound] App 目录扫描完成：\(found.count) 个第三方 App")
            }
        }
    }
}

/// App 选择列表（点选后回调给提示音模块作为当前目标）。
struct AppPickerView: View {
    @StateObject private var catalog = AppCatalog()
    @Binding var selection: LaunchArtworkApp
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch catalog.state {
            case .idle, .scanning:
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在扫描已装 App（LaunchServices 数据库）…")
                        .font(.footnote).foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let text):
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(Color.secondary)
                    Text("扫描失败").font(.headline)
                    Text(text).font(.footnote).foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let count):
                List(catalog.apps) { app in
                    Button {
                        selection = app
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).foregroundStyle(Color.primary)
                                Text(app.id).font(.caption2)
                                    .foregroundStyle(Color.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if app.id == selection.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
                .overlay {
                    if count == 0 {
                        VStack(spacing: 8) {
                            Image(systemName: "app.dashed").font(.largeTitle).foregroundStyle(Color.secondary)
                            Text("没有可用的第三方 App").font(.headline)
                            Text("逃逸通道可能不可用（App Group 未放行时 LaunchServices 数据库也读不到）。")
                                .font(.footnote).foregroundStyle(Color.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                    }
                }
            }
        }
        .navigationTitle("选择 App")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { catalog.scan() }
        .refreshable { catalog.scan() }
    }
}

// MARK: - 用户铃声库

@MainActor
final class RingtonesModel: ObservableObject {
    static let dir = "/private/var/mobile/Media/Ringtones"

    struct Ringtone: Identifiable {
        let name: String
        let size: Int64
        let duration: Double
        var id: String { name }
    }

    enum Phase: Equatable {
        case idle
        case ready(count: Int)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var items: [Ringtone] = []
    @Published private(set) var busy = false

    /// 拿铃声目录（/var/mobile/Media/Ringtones）的沙盒访问。
    /// hotd0g photos 路线优先（27.2 上 worse_query 对 Media 路径 -6），
    /// worse_query 后备。nonisolated：后台线程直接调用。
    nonisolated private func withEscape<T>(_ body: (Int64) throws -> T) throws -> T {
        do {
            Hotd0g.installLogger()
            try Hotd0g.grantPhotos(RingtonesModel.dir)
            return try body(-1)
        } catch {
            LogStore.shared.append("[escape] hotd0g 铃声通道失败：\(error.localizedDescription)")
        }
        var handle = worse_query(RingtonesModel.dir, SoundApps.wechat.id, false, true)
        if handle < 0 {
            handle = worse_query(RingtonesModel.dir, SoundApps.wechat.id, true, true)
        }
        guard handle >= 0 else {
            throw CustomizationFailure("无法逃逸到铃声目录（hotd0g 与 worse_query 都不可用）")
        }
        defer { worse_query_release(handle) }
        return try body(handle)
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let result: [Ringtone] = try self?.withEscape { _ in
                    guard FileManager.default.fileExists(atPath: dir) else { return [] }
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    return names
                        .filter { !$0.hasPrefix(".") && ($0 as NSString).pathExtension.lowercased() == "m4r" }
                        .compactMap { name in
                            let path = dir + "/" + name
                            guard let st = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
                            let size = (st[.size] as? NSNumber)?.int64Value ?? 0
                            // 拿时长：读头几十 KB 就够 AVAudioFile 解析
                            let fd = open(path, O_RDONLY)
                            guard fd >= 0 else { return nil }
                            defer { close(fd) }
                            var head = [UInt8](repeating: 0, count: 256 * 1024)
                            let n = read(fd, &head, head.count)
                            let data = n > 0 ? Data(head[0..<n]) : Data()
                            let duration = (try? AppSoundCodec.inspect(data, extension: "m4r").duration) ?? 0
                            return Ringtone(name: name, size: size, duration: duration)
                        }
                } ?? []
                DispatchQueue.main.async {
                    self?.items = result
                    self?.phase = .ready(count: result.count)
                    LogStore.shared.append("[ringtone] 铃声库：\(result.count) 个文件")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.phase = .failed(error.localizedDescription)
                    LogStore.shared.append("[ringtone] 扫描失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 导入音频 → AAC .m4r → 写入铃声库。
    func importRingtone(from url: URL) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let suffix = url.pathExtension.lowercased()
                guard AppSoundDirectory.importExtensions.contains(suffix) else {
                    throw CustomizationFailure("不支持的音频格式。")
                }
                let data = try Data(contentsOf: url)
                _ = try AppSoundCodec.inspect(data, extension: suffix)

                // AAC 转 m4r（m4r 与 m4a 同容器；铃声 ≤30s 沿用现有上限）
                let m4r = try AppSoundCodec.namedReplacement(
                    data, suffix: suffix,
                    targetSuffix: "m4a")   // AVAudioFile 只认 m4a 容器，写入时改扩展名

                let baseName = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "/", with: "_")
                let target = Self.dir + "/" + baseName + ".m4r"
                try self?.withEscape { _ in
                    try data_write(target, m4r)
                    guard let readback = try? Data(contentsOf: URL(fileURLWithPath: target)),
                          readback == m4r else {
                        throw CustomizationFailure("写后读校验失败")
                    }
                }
                LogStore.shared.append("[ringtone] 已导入：\(baseName).m4r（\(m4r.count)B）")
                DispatchQueue.main.async { self?.refresh() }
            } catch {
                LogStore.shared.append("[ringtone] 导入失败：\(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func delete(_ item: Ringtone) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                try self?.withEscape { _ in
                    let path = Self.dir + "/" + item.name
                    if unlink(path) != 0 {
                        throw CustomizationFailure("删除失败：\(String(cString: strerror(errno)))")
                    }
                }
                LogStore.shared.append("[ringtone] 已删除：\(item.name)")
                DispatchQueue.main.async { self?.refresh() }
            } catch {
                LogStore.shared.append("[ringtone] 删除失败：\(error.localizedDescription)")
            }
        }
    }
}

/// 简单写文件（铃声库目录，权限 0644）。
private func data_write(_ path: String, _ data: Data) throws {
    let fd = open(path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, 0o644)
    guard fd >= 0 else { throw CustomizationFailure("open: \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    try data.withUnsafeBytes { raw in
        var remaining = raw.count
        var base = raw.baseAddress
        while remaining > 0 {
            let n = write(fd, base, remaining)
            guard n > 0 else { throw CustomizationFailure("write: \(String(cString: strerror(errno)))") }
            remaining -= n
            base = base?.advanced(by: n)
        }
    }
    fsync(fd)
}

// MARK: - 铃声库 UI

struct RingtonesView: View {
    @StateObject private var model = RingtonesModel()
    @State private var showImporter = false

    var body: some View {
        List {
            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("导入音频为铃声（自动转 AAC）", systemImage: "square.and.arrow.down")
                }
                .disabled(model.busy)
            } footer: {
                Text("铃声出现在 设置 → 声音与触感 → 电话铃声/短信铃声 列表里，全系统可用。时长上限 30 秒。")
            }

            Section("铃声库（\(model.items.count)）") {
                if model.items.isEmpty {
                    Text("空。导入的音频会以 .m4r 出现在这里。")
                        .font(.footnote).foregroundStyle(Color.secondary)
                } else {
                    ForEach(model.items) { item in
                        HStack {
                            Image(systemName: "music.note")
                                .foregroundStyle(NCTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).lineLimit(1)
                                Text("\(String(format: "%.1f", item.duration))s · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
                                    .font(.caption2).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for index in indexSet { model.delete(model.items[index]) }
                    }
                }
            }

            NCNoticeSection(title: "须知", items: [
                "铃声目录 /var/mobile/Media/Ringtones 在数据卷上，逃逸可写；/System 内置 UI 音效在密封系统卷上，不尝试替换（需要越狱）。"
            ])
        }
        .navigationTitle("系统铃声库")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refresh() }
        .refreshable { model.refresh() }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.audio],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.importRingtone(from: url)
            }
        }
    }
}
private let callToneStartCafB64 = "Y2FmZgABAABkZXNjAAAAAAAAACBA53AAAAAAAG9wdXMAAAAAAAAAAAAAA8AAAAABAAAAAGNoYW4AAAAAAAAADABkAAEAAAAAAAAA"
    + "AGluZm8AAAAAAAAAGQAAAAFlbmNvZGVyAExhdmY2MS43LjEwMgBkYXRhAAAAAAAAAMcAAAAA+P/++P/++P/++P/++P/++P/++P/+"
    + "+P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/+"
    + "+P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/+"
    + "+P/++P/++P/++P/++P/++P/++P/++P/+cGFrdAAAAAAAAABZAAAAAAAAAEEAAAAAAADzwAAAAAAAAAAAAwMDAwMDAwMDAwMDAwMD"
    + "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM="

private let callToneStartM4aB64 = "AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAABDJtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAHKwABAAABAAAAAAAA"
    + "AAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAADXXRy"
    + "YWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAHKwAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAA"
    + "AAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAByoAAAQAAAEAAAAAAtVtZGlhAAAAIG1kaGQAAAAA"
    + "AAAAAAAAAAAAAKxEAAFAAFXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAKAbWluZgAA"
    + "ABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAJEc3RibAAAAGpzdHNkAAAAAAAAAAEA"
    + "AABabXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAAKxEAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAfQAAAAFqwWA"
    + "gIAFEghW5QAGgICAAQIAAAAYc3R0cwAAAAAAAAABAAAAUAAABAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAFAAAAABAAABVHN0c3oA"
    + "AAAAAAAAAAAAAFAAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAE"
    + "AAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAA"
    + "BAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAA"
    + "AAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQA"
    + "AAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABRzdGNvAAAAAAAAAAEAAAReAAAAGnNncGQBAAAAcm9sbAAAAAIAAAAB"
    + "//8AAAAcc2JncAAAAAByb2xsAAAAAQAAAFAAAAABAAAAYXVkdGEAAABZbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwA"
    + "AAAAAAAAAAAAAAAsaWxzdAAAACSpdG9vAAAAHGRhdGEAAAABAAAAAExhdmY2MS43LjEwMgAAAAhmcmVlAAABWW1kYXTeAgBMYXZj"
    + "NjEuMTkuMTAxAAIwQA4BGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcB"
    + "GCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAH"
    + "ARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARgg"
    + "BwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEY"
    + "IAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAH"

private let callToneStopHeaderB64 = "Y2FmZgABAABkZXNjAAAAAAAAACBA53AAAAAAAGxwY20AAAACAAAAAgAAAAEAAAABAAAAEGNoYW4AAAAAAAAADABkAAEAAAAAAAAA"
    + "AGluZm8AAAAAAAAAGQAAAAFlbmNvZGVyAExhdmY2MS43LjEwMgBkYXRhAAAAAAACl6gAAAAA"

private let callToneStopZeros = 169892

// MARK: - 通话录音提示音（静音覆盖）

/// 系统通话录音「开始/结束」提示音文件位于 CallServices/Greetings/default：
///   StartDisclosureWithTone.m4a / StartDisclosure.caf / StopDisclosure.caf
/// 机制逆向自 IPCCWatch 5.1：不改名、不删除 —— 先把原文件备份到
/// `.nightcat-backups/`，再用内嵌的静音音频**覆盖**同名文件，系统播放的就是静音；
/// 「恢复提示音」把备份原样写回。旧版（v1.9.13 及以前）把 AirBeep* 改名成
/// `.nightcat-bak` 的做法无效（系统读的是上面三个文件名），这里会顺带撤销/还原。

struct CallToneFileState: Identifiable {
    let id = UUID()
    let name: String
    let exists: Bool
    let silenced: Bool
    let size: Int
    let hasBackup: Bool
}

@MainActor
final class CallToneModel: ObservableObject {
    static let dir = "/private/var/mobile/Library/CallServices/Greetings/default"
    static let backupDir = dir + "/.nightcat-backups"
    static let legacySuffix = ".nightcat-bak"

    // 静音素材（内嵌，取自 IPCCWatch 5.1 的静音音频）：
    //   开始提示音 → opus CAF（425B）/ m4a（1455B）
    //   结束提示音 → LPCM CAF（129B 头 + 169892B 全零采样 = 170021B）
    static let startCafData: Data = Data(base64Encoded: callToneStartCafB64) ?? Data()
    static let startM4aData: Data = Data(base64Encoded: callToneStartM4aB64) ?? Data()
    static let stopCafData: Data = {
        var d = Data(base64Encoded: callToneStopHeaderB64) ?? Data()
        d.append(Data(count: callToneStopZeros))
        return d
    }()

    struct Target {
        let name: String
        let payload: Data
        let optional: Bool
    }

    static let targets: [Target] = [
        Target(name: "StartDisclosureWithTone.m4a", payload: startM4aData, optional: false),
        Target(name: "StartDisclosure.caf", payload: startCafData, optional: false),
        Target(name: "StopDisclosure.caf", payload: stopCafData, optional: true),
    ]

    @Published private(set) var busy = false
    @Published private(set) var reachable = false
    @Published private(set) var phaseText = "未检测"
    @Published private(set) var states: [CallToneFileState] = []
    @Published private(set) var legacyFiles: [String] = []
    @Published var lastNotice: String?   // 操作完成弹窗（成功/失败统一反馈）

    var silencedCount: Int { states.filter { $0.silenced }.count }
    var existingCount: Int { states.filter { $0.exists }.count }

    nonisolated private func withEscape<T>(_ body: (Int64) throws -> T) throws -> T {
        do {
            Hotd0g.installLogger()
            // CallServices 在 /private/var/mobile/Library 下 → 走普通 bookmark 通道
            // （grantPhotos 只覆盖 Containers/Media，旧版用错通道才总失败）。
            try Hotd0g.grant(CallToneModel.dir)
            return try body(-1)
        } catch {
            LogStore.shared.append("[calltone] hotd0g 通道失败：\(error.localizedDescription)")
        }
        var handle = worse_query(CallToneModel.dir, SoundApps.wechat.id, false, true)
        if handle < 0 { handle = worse_query(CallToneModel.dir, SoundApps.wechat.id, true, true) }
        guard handle >= 0 else { throw CustomizationFailure("无法逃逸到通话提示音目录") }
        defer { worse_query_release(handle) }
        return try body(handle)
    }

    // MARK: POSIX 读写

    nonisolated private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    nonisolated private static func readData(_ path: String) -> Data? {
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

    nonisolated private static func writeData(_ path: String, _ data: Data, create: Bool = false) throws {
        let flags: Int32 = create ? (O_CREAT | O_WRONLY | O_TRUNC) : (O_WRONLY | O_TRUNC)
        let fd = open(path, flags, 0o644)
        guard fd >= 0 else {
            throw CustomizationFailure("open \(path)：\(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            var remaining = raw.count
            var base = raw.baseAddress
            while remaining > 0 {
                let n = write(fd, base, remaining)
                guard n > 0 else {
                    throw CustomizationFailure("write \(path)：\(String(cString: strerror(errno)))")
                }
                remaining -= n
                base = base?.advanced(by: n)
            }
        }
        fsync(fd)
    }

    // MARK: 检测

    func refresh() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        let backupDir = Self.backupDir
        let targets = Self.targets
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let r: (Bool, [CallToneFileState], [String]) = try self?.withEscape { _ in
                    guard Self.exists(dir) else { return (false, [], []) }
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    var list: [CallToneFileState] = []
                    for t in targets {
                        let full = dir + "/" + t.name
                        let present = Self.exists(full)
                        let data = present ? Self.readData(full) : nil
                        let silenced = data != nil && data! == t.payload
                        let backup = Self.exists(backupDir + "/" + t.name)
                        list.append(CallToneFileState(name: t.name, exists: present, silenced: silenced,
                                                      size: data?.count ?? 0, hasBackup: backup))
                    }
                    let legacy = names.filter { $0.hasPrefix("AirBeep") && $0.hasSuffix(Self.legacySuffix) }
                    return (true, list, legacy)
                } ?? (false, [], [])
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.reachable = r.0
                    self.states = r.1
                    self.legacyFiles = r.2
                    let total = r.1.filter { $0.exists }.count
                    let done = r.1.filter { $0.silenced }.count
                    self.phaseText = r.0 ? (done > 0 ? "已静音 \(done)/\(total)" : "未静音") : "目录不可达"
                    LogStore.shared.append("[calltone] 检测：可达=\(r.0) 目标文件=\(total) 已静音=\(done) 旧版改名残留=\(r.2.count)")
                }
            } catch {
                DispatchQueue.main.async { self?.phaseText = "检测失败：\(error.localizedDescription)" }
            }
        }
    }

    // MARK: 静音（备份 + 覆盖）

    func silence() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        let backupDir = Self.backupDir
        let targets = Self.targets
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let summary: String = try self?.withEscape { _ -> String in
                    guard Self.exists(dir) else {
                        throw CustomizationFailure("提示音目录不存在：\(dir)")
                    }
                    var names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    // 1) 先撤销旧版改名遗留（AirBeep*.nightcat-bak → 原名），
                    //    否则系统找不到文件或仍播原提示音。
                    var restoredLegacy = 0
                    for n in names where n.hasPrefix("AirBeep") && n.hasSuffix(Self.legacySuffix) {
                        let bak = dir + "/" + n
                        let orig = dir + "/" + String(n.dropLast(Self.legacySuffix.count))
                        if rename(bak, orig) == 0 { restoredLegacy += 1 }
                    }
                    if restoredLegacy > 0 {
                        names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    }
                    // 2) 备份目录
                    if mkdir(backupDir, 0o755) != 0 && errno != EEXIST {
                        throw CustomizationFailure("mkdir .nightcat-backups：\(String(cString: strerror(errno)))")
                    }
                    var replaced: [String] = []
                    var already: [String] = []
                    var missing: [String] = []
                    var failed: [String] = []
                    for t in targets {
                        let full = dir + "/" + t.name
                        guard Self.exists(full) else { missing.append(t.name); continue }
                        let current = Self.readData(full)
                        if current == t.payload { already.append(t.name); continue }
                        // 备份原文件（已有备份不覆盖，保留最早的原件）
                        let bak = backupDir + "/" + t.name
                        if !Self.exists(bak), let orig = current {
                            try Self.writeData(bak, orig, create: true)
                        }
                        do {
                            try Self.writeData(full, t.payload)
                            let check = Self.readData(full)
                            if check == t.payload { replaced.append(t.name) } else { failed.append(t.name + "（回读不一致）") }
                        } catch {
                            failed.append(t.name + "（\(error.localizedDescription)）")
                        }
                    }
                    let presentTargets = targets.filter { Self.exists(dir + "/" + $0.name) }
                    if presentTargets.isEmpty {
                        let listing = names.filter { !$0.hasPrefix(".") }.prefix(20).joined(separator: ", ")
                        throw CustomizationFailure("目录里没有系统提示音文件（StartDisclosure*.caf / StopDisclosure.caf）。当前内容：\(listing.isEmpty ? "空" : listing)")
                    }
                    var parts: [String] = []
                    parts.append("覆盖静音 \(replaced.count) 个")
                    if !already.isEmpty { parts.append("本就静音 \(already.count) 个") }
                    if !missing.isEmpty { parts.append("不存在 \(missing.count) 个") }
                    if !failed.isEmpty { parts.append("失败：\(failed.joined(separator: "、"))") }
                    if restoredLegacy > 0 { parts.append("已撤销旧版改名 \(restoredLegacy) 个") }
                    return parts.joined(separator: "，")
                } ?? ""
                LogStore.shared.append("[calltone] 静音完成：\(summary)")
                DispatchQueue.main.async {
                    // 先复位 busy，否则 refresh() 的 guard !busy 会直接 return，状态不刷新（需退出再进才更新）。
                    self?.busy = false
                    self?.refresh()
                    self?.lastNotice = "静音完成：\(summary)。改动立即生效；打一次录音电话验证，若仍响请重启手机后再试一次。"
                }
            } catch {
                LogStore.shared.append("[calltone] 静音失败：\(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.phaseText = "静音失败：\(error.localizedDescription)"
                    self?.lastNotice = "静音失败：\(error.localizedDescription)。请重试一次；若仍失败请在日志页查看详情。"
                }
            }
        }
    }

    // MARK: 恢复（备份写回）

    func restore() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        let backupDir = Self.backupDir
        let targets = Self.targets
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let summary: String = try self?.withEscape { _ -> String in
                    var restored: [String] = []
                    var failed: [String] = []
                    for t in targets {
                        let full = dir + "/" + t.name
                        let bak = backupDir + "/" + t.name
                        guard let orig = Self.readData(bak) else { continue }
                        do {
                            try Self.writeData(full, orig, create: true)
                            let check = Self.readData(full)
                            if check == orig {
                                restored.append(t.name)
                                unlink(bak)
                            } else {
                                failed.append(t.name + "（回读不一致）")
                            }
                        } catch {
                            failed.append(t.name + "（\(error.localizedDescription)）")
                        }
                    }
                    // 旧版改名遗留也一并还原
                    var legacy = 0
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    for n in names where n.hasPrefix("AirBeep") && n.hasSuffix(Self.legacySuffix) {
                        let bak = dir + "/" + n
                        let orig = dir + "/" + String(n.dropLast(Self.legacySuffix.count))
                        if rename(bak, orig) == 0 { legacy += 1 }
                    }
                    var parts: [String] = []
                    parts.append("恢复原文件 \(restored.count) 个")
                    if legacy > 0 { parts.append("还原旧版改名 \(legacy) 个") }
                    if !failed.isEmpty { parts.append("失败：\(failed.joined(separator: "、"))") }
                    if restored.isEmpty && legacy == 0 && failed.isEmpty { parts.append("没有可恢复的备份") }
                    return parts.joined(separator: "，")
                } ?? ""
                LogStore.shared.append("[calltone] 恢复完成：\(summary)")
                DispatchQueue.main.async {
                    self?.busy = false
                    self?.refresh()
                    self?.lastNotice = "恢复完成：\(summary)。系统提示音已写回原件。"
                }
            } catch {
                LogStore.shared.append("[calltone] 恢复失败：\(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.phaseText = "恢复失败：\(error.localizedDescription)"
                    self?.lastNotice = "恢复失败：\(error.localizedDescription)。"
                }
            }
        }
    }
}

struct CallToneView: View {
    @StateObject private var model = CallToneModel()

    var body: some View {
        List {
            Section("状态") {
                NCStatusRow("提示音目录", model.reachable ? "可达 ✔" : "不可达",
                            tone: model.reachable ? .ok : .bad)
                NCStatusRow("系统提示音文件", "\(model.existingCount) / \(CallToneModel.targets.count) 个",
                            tone: model.existingCount > 0 ? .idle : .warn)
                NCStatusRow("已静音", "\(model.silencedCount) 个",
                            tone: model.silencedCount > 0 ? .ok : .idle)
                ForEach(model.states) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name).font(.system(size: 11, design: .monospaced))
                            Text(s.exists ? "\(s.size) B\(s.hasBackup ? " · 已备份原件" : "")" : "文件不存在")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if s.silenced {
                            Text("已静音").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                        } else if s.exists {
                            Text("原声").font(.caption2).foregroundStyle(.orange)
                        } else {
                            Text("缺失").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.legacyFiles.isEmpty {
                    Text("旧版改名残留：\(model.legacyFiles.count) 个（点「静音」或「恢复」会自动还原）")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            Section {
                Button {
                    model.silence()
                } label: {
                    Label("关闭通话录音提示音（静音覆盖）", systemImage: "bell.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(NCTheme.accent)
                .disabled(model.busy || !model.reachable)

                Button {
                    model.restore()
                } label: {
                    Label("恢复提示音", systemImage: "bell.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy || (model.silencedCount == 0 && model.legacyFiles.isEmpty))

                if model.busy { HStack(spacing: 8) { ProgressView(); Text("处理中…").font(.footnote).foregroundStyle(.secondary) } }
            } footer: {
                Text("原理：先备份原文件到 .nightcat-backups，再用静音音频覆盖 StartDisclosureWithTone.m4a / StartDisclosure.caf / StopDisclosure.caf，录音开始与结束的系统提示音即变为静音；随时可一键恢复原文件。改完打一次录音电话验证，若仍响请重启手机后再试。")
            }
        }
        .navigationTitle("通话录音提示音")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refresh() }
        .refreshable { model.refresh() }
        .alert("通话录音提示音", isPresented: Binding(
            get: { model.lastNotice != nil },
            set: { if !$0 { model.lastNotice = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.lastNotice ?? "")
        }
    }
}
