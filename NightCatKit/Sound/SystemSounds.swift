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
                                .foregroundStyle(Color.accentColor)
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

            Section("须知") {
                Text("铃声目录 /var/mobile/Media/Ringtones 在数据卷上，逃逸可写；/System 内置 UI 音效在密封系统卷上，不尝试替换（需要越狱）。")
                    .font(.footnote).foregroundStyle(Color.secondary)
            }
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
// MARK: - 通话录音提示音（AirBeep 静音）

@MainActor
final class CallToneModel: ObservableObject {
    static let dir = "/private/var/mobile/Library/CallServices/Greetings/default"

    @Published private(set) var busy = false
    @Published private(set) var beepFiles: [String] = []
    @Published private(set) var silencedCount = 0
    @Published private(set) var reachable = false
    @Published private(set) var phaseText = "未检测"

    nonisolated private func withEscape<T>(_ body: (Int64) throws -> T) throws -> T {
        do {
            Hotd0g.installLogger()
            try Hotd0g.grantPhotos(CallToneModel.dir)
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

    func refresh() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let r: (Bool, [String], Int) = try self?.withEscape { _ in
                    guard FileManager.default.fileExists(atPath: dir) else { return (false, [], 0) }
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    let beeps = names.filter { $0.hasPrefix("AirBeep") && !$0.hasSuffix(".nightcat-bak") }
                    let silenced = names.filter { $0.hasPrefix("AirBeep") && $0.hasSuffix(".nightcat-bak") }.count
                    return (true, beeps, silenced)
                } ?? (false, [], 0)
                DispatchQueue.main.async {
                    self?.reachable = r.0
                    self?.beepFiles = r.1
                    self?.silencedCount = r.2
                    self?.phaseText = r.0 ? "目录可达" : "目录不可达"
                    LogStore.shared.append("[calltone] 检测：可达=\(r.0) 提示音文件=\(r.1.count) 已静音=\(r.2)")
                }
            } catch {
                DispatchQueue.main.async { self?.phaseText = "检测失败：\(error.localizedDescription)" }
            }
        }
    }

    func silence() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let moved = try self?.withEscape { _ -> Int in
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    var n = 0
                    for name in names where name.hasPrefix("AirBeep") && !name.hasSuffix(".nightcat-bak") {
                        let src = dir + "/" + name
                        let bak = src + ".nightcat-bak"
                        if rename(src, bak) == 0 { n += 1 }
                    }
                    return n
                } ?? 0
                LogStore.shared.append("[calltone] 已静音 \(moved) 个通话提示音文件（改名为 .nightcat-bak）")
                DispatchQueue.main.async { self?.refresh() }
            } catch {
                LogStore.shared.append("[calltone] 静音失败：\(error.localizedDescription)")
            }
        }
    }

    func restore() {
        guard !busy else { return }
        busy = true
        let dir = Self.dir
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DispatchQueue.main.async { self?.busy = false } }
            do {
                let n = try self?.withEscape { _ -> Int in
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
                    var c = 0
                    for name in names where name.hasSuffix(".nightcat-bak") {
                        let bak = dir + "/" + name
                        let src = String(bak.dropLast(".nightcat-bak".count))
                        if rename(bak, src) == 0 { c += 1 }
                    }
                    return c
                } ?? 0
                LogStore.shared.append("[calltone] 已恢复 \(n) 个提示音文件")
                DispatchQueue.main.async { self?.refresh() }
            } catch {
                LogStore.shared.append("[calltone] 恢复失败：\(error.localizedDescription)")
            }
        }
    }
}

struct CallToneView: View {
    @StateObject private var model = CallToneModel()

    var body: some View {
        List {
            Section("状态") {
                HStack {
                    Text("提示音目录"); Spacer()
                    Text(model.reachable ? "可达 ✔" : "不可达")
                        .foregroundStyle(model.reachable ? Color.secondary : Color.orange)
                }
                HStack { Text("AirBeep 文件"); Spacer(); Text("\(model.beepFiles.count) 个").foregroundStyle(.secondary) }
                HStack {
                    Text("已静音"); Spacer()
                    Text("\(model.silencedCount) 个").foregroundStyle(model.silencedCount > 0 ? Color.green : Color.secondary)
                }
                ForEach(model.beepFiles, id: \.self) { n in
                    Text(n).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            Section {
                Button {
                    model.silence()
                } label: {
                    Label("关闭通话录音提示音（静音）", systemImage: "bell.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy || !model.reachable)

                Button {
                    model.restore()
                } label: {
                    Label("恢复提示音", systemImage: "bell.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy || model.silencedCount == 0)

                if model.busy { HStack(spacing: 8) { ProgressView(); Text("处理中…").font(.footnote).foregroundStyle(.secondary) } }
            } footer: {
                Text("原理：把通话录音开始/结束的系统提示音（AirBeep）改名为 .nightcat-bak 备份，录音时就不再响提示音；随时可一键恢复。改完打一次录音电话验证。")
            }
        }
        .navigationTitle("通话录音提示音")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refresh() }
        .refreshable { model.refresh() }
    }
}
