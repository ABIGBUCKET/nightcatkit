// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors
// 派生自 GestaltX（GPL-3.0）的 AppSoundViews.swift。裁剪说明：
// ① 移除「通知音捕获」链路（CapturedSoundStore / DeviceConsole / VPN 回环）；
// ② 移除应用目录（目标固定为微信）；
// ③ 同名覆盖改为手动输入文件名（无捕获线索时由用户精确给出）。
import SwiftUI
import AVFAudio
import UIKit
import Combine

@MainActor
final class AppSoundModel: ObservableObject {
    @Published private(set) var files: [AppSoundEntry] = []
    @Published private(set) var partial = false
    @Published private(set) var busy = false
    @Published private(set) var selection: AppSoundSelection?
    @Published private(set) var draft: Data?
    @Published private(set) var draftNamed: Data?
    @Published var message: String?
    private var player: AVAudioPlayer?
    private let store = AppSoundStore(storage: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NightCatKit/Audio"), device: UIDevice.current.identifierForVendor?.uuidString ?? "")

    func scan(_ app: LaunchArtworkApp) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { let result = try await store.scan(app); files = result.files; partial = result.partial }
        catch is CancellationError { }
        catch { NSLog("NightCatKit Audio scan failed for \(app.id): \(error)"); message = error.localizedDescription }
    }

    func select(_ entry: AppSoundEntry, app: LaunchArtworkApp) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        stop(); draft = nil; selection = nil
        do { selection = try await store.select(entry, app: app) }
        catch { NSLog("NightCatKit Audio select failed for \(app.id)/\(entry.path): \(error)"); message = error.localizedDescription }
    }
    func choose(_ url: URL) async {
        guard !busy, let selection else { return }
        busy = true; defer { busy = false }
        stop()
        do { draft = try await store.prepare(url, selection: selection) }
        catch { message = error.localizedDescription }
    }
    func chooseNamed(_ url: URL, name: String) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        stop()
        do { draftNamed = try await store.prepareNamed(url, name: name) }
        catch { message = error.localizedDescription }
    }
    func createNamed(_ name: String, app: LaunchArtworkApp) async -> Bool {
        guard !busy, let data = draftNamed else { return false }
        busy = true; defer { busy = false }
        stop()
        do {
            try await store.createNamed(name, data: data, app: app)
            draftNamed = nil
            message = L("Audio replaced.")
            return true
        } catch { NSLog("NightCatKit Audio create failed for \(app.id)/\(name): \(error)"); message = error.localizedDescription; return false }
    }
    func play(replacement: Bool) {
        let data: Data?
        if replacement { data = draft ?? draftNamed } else { data = selection?.current.data }
        guard let data else { return }
        do {
            stop()
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(data: data)
            guard player?.play() == true else { throw CustomizationFailure("This audio format is not supported.") }
        } catch { message = error.localizedDescription }
    }
    func stop() {
        player?.stop(); player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func discard() { stop(); draft = nil; draftNamed = nil }
    func apply(_ app: LaunchArtworkApp, restore: Bool = false) async {
        guard !busy, let selection else { return }
        busy = true; defer { busy = false }
        stop()
        do {
            if restore { try await store.restore(selection, app: app) }
            else if let draft { try await store.apply(draft, selection: selection, app: app) }
            else { return }
            draft = nil
            let result = try await store.scan(app)
            files = result.files; partial = result.partial
            if let entry = files.first(where: { $0.id == selection.entry.id }) {
                self.selection = try await store.select(entry, app: app)
            } else { self.selection = nil }
            message = L(restore ? "Original audio restored." : "Audio replaced.")
        } catch {
            NSLog("NightCatKit Audio \(restore ? "restore" : "apply") failed for \(app.id)/\(selection.entry.path): \(error)")
            message = error.localizedDescription
        }
    }
}

extension String {
    /// 引擎层写操作成功提示（英文键 → 中文）。
    var localizedSoundMessage: String { L(self) }
}

struct SoundFilesView: View {
    let app: LaunchArtworkApp
    @StateObject private var model = AppSoundModel()
    @State private var search = ""
    var body: some View {
        List {
            if model.busy { HStack { ProgressView(); Text("读取中…") }.foregroundStyle(.secondary) }
            ForEach(model.files.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }) { entry in
                NavigationLink { SoundEditor(app: app, entry: entry) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text((entry.path as NSString).lastPathComponent).lineLimit(1)
                        Text(entry.group.map { $0 + "/" + entry.path } ?? entry.path)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if !model.busy && model.files.isEmpty {
                Section {
                    Text("微信的 Library/Sounds 下暂时没有音频文件。")
                        .foregroundStyle(.secondary)
                    Text("微信自带提示音多数打包在安装包内，不在数据容器里。要换它们，请用「同名覆盖」：输入提示音的精确文件名，写入同名音频，系统会优先使用数据容器里的这份。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if model.partial { Section { Text("部分目录无法读取，或扫描达到数量上限。").foregroundStyle(.secondary) } }
            if !model.files.isEmpty {
                Section {} footer: { Text("列表里不一定是当前生效的提示音，替换前先试听确认。") }
            }
        }
        .navigationTitle(app.name).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Button { Task { await model.scan(app) } } label: { Image(systemName: "arrow.clockwise") }.disabled(model.busy)
        } }
        .task { await model.scan(app) }
        .onAppear { Task { await model.scan(app) } }
        .alert("微信提示音", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) { model.message = nil }
        } message: { Text(model.message?.localizedSoundMessage ?? "") }
    }
}

struct SoundEditor: View {
    let app: LaunchArtworkApp
    let entry: AppSoundEntry
    @StateObject private var model = AppSoundModel()
    @State private var importsAudio = false
    @State private var confirmsApply = false
    @State private var confirmsRestore = false
    var body: some View {
        List {
            Section {
                Text(entry.group.map { $0 + "/" + entry.path } ?? entry.path).font(.footnote).textSelection(.enabled)
                Button { model.play(replacement: false) } label: { Label("试听当前音频", systemImage: "play.fill") }
                    .disabled(model.selection == nil)
                Button { importsAudio = true } label: { Label("选择替换音频", systemImage: "square.and.arrow.down") }
                    .disabled(model.selection == nil)
                if model.draft != nil {
                    Button { model.play(replacement: true) } label: { Label("试听替换音频", systemImage: "play.fill") }
                    Button { model.discard() } label: { Label("放弃修改", systemImage: "xmark") }.tint(.red)
                }
            }
            Section {
                Button { confirmsApply = true } label: { Label("应用修改", systemImage: "checkmark") }.disabled(model.draft == nil)
                Button { confirmsRestore = true } label: { Label("还原原始音频", systemImage: "arrow.uturn.backward") }
                    .disabled(model.selection?.canRestore != true)
            }
        }
        .disabled(model.busy)
        .navigationTitle((entry.path as NSString).lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if model.busy { ProgressView() } } }
        .task { await model.select(entry, app: app) }
        .sheet(isPresented: $importsAudio) {
            SoundFilePicker { result in
                importsAudio = false
                switch result {
                case .success(let url): Task { await model.choose(url) }
                case .failure(let error):
                    if (error as NSError).code != CocoaError.userCancelled.rawValue {
                        model.message = error.localizedDescription
                    }
                }
            }
            .ignoresSafeArea()
        }
        .alert("应用这些修改？", isPresented: $confirmsApply) {
            Button("取消", role: .cancel) {}
            Button("应用") { Task { await model.apply(app) } }
        }
        .alert("还原原始音频", isPresented: $confirmsRestore) {
            Button("取消", role: .cancel) {}
            Button("还原") { Task { await model.apply(app, restore: true) } }
        }
        .alert("微信提示音", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) { model.message = nil }
        } message: { Text(model.message?.localizedSoundMessage ?? "") }
    }
}

/// 手动同名覆盖：在微信数据容器 Library/Sounds 写入与微信内置提示音
/// 同名的音频文件，系统会优先于安装包内的资源使用它。
struct NamedOverrideView: View {
    let app: LaunchArtworkApp
    @StateObject private var model = AppSoundModel()
    @State private var name = ""
    @State private var importsAudio = false
    @State private var confirmsCreate = false
    @FocusState private var nameFocused: Bool
    private var nameValid: Bool { AppSoundStore.validNewName(name) }

    var body: some View {
        List {
            Section {
                TextField("例如：in.caf", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($nameFocused)
                    .font(.system(.body, design: .monospaced))
                if !name.isEmpty && !nameValid {
                    Text("文件名只能包含字母、数字、点号，且扩展名必须是 wav/caf/aif/aiff/m4a/mp3/aac/flac。")
                        .font(.footnote).foregroundStyle(NCTheme.amber)
                }
            } header: {
                Text("提示音文件名（含扩展名）")
            } footer: {
                Text("写入后会生成 微信/Library/Sounds/该文件名。微信推送提示音使用这个名字时，系统就会播放你导入的音频。")
            }
            Section {
                Button { importsAudio = true } label: { Label("选择音频", systemImage: "square.and.arrow.down") }
                    .disabled(!nameValid)
                if model.draftNamed != nil {
                    Button { model.play(replacement: true) } label: { Label("试听", systemImage: "play.fill") }
                    Button { model.discard() } label: { Label("放弃修改", systemImage: "xmark") }.tint(.red)
                }
            }
            Section {
                Button { confirmsCreate = true } label: { Label("写入同名提示音", systemImage: "checkmark") }
                    .disabled(model.draftNamed == nil)
            }
            Section("怎么找文件名") {
                Text("常见微信提示音文件名可在社区资料中查到（经典提示音通常是 in.caf 一类）。名字必须与微信实际使用的一致，系统才会采用覆盖文件。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(model.busy)
        .navigationTitle("同名覆盖").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if model.busy { ProgressView() } } }
        .sheet(isPresented: $importsAudio) {
            SoundFilePicker { result in
                importsAudio = false
                switch result {
                case .success(let url): Task { await model.chooseNamed(url, name: name) }
                case .failure(let error):
                    if (error as NSError).code != CocoaError.userCancelled.rawValue {
                        model.message = error.localizedDescription
                    }
                }
            }
            .ignoresSafeArea()
        }
        .alert("写入同名提示音？", isPresented: $confirmsCreate) {
            Button("取消", role: .cancel) {}
            Button("写入") {
                Task {
                    if await model.createNamed(name, app: app) { name = "" }
                }
            }
        }
        .alert("微信提示音", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) { model.message = nil }
        } message: { Text(model.message?.localizedSoundMessage ?? "") }
    }
}
