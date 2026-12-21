// SPDX-License-Identifier: GPL-3.0-only
//
//  ContentView.swift
//  QPE 5G 工具主界面。
//

import SwiftUI

struct FiveGTabView: View {
    @StateObject private var store = CarrierStore.shared
    @ObservedObject private var log = LogStore.shared

    @AppStorage("qpe5g.plmn") private var plmn = "46001"
    @AppStorage("qpe5g.freeRoaming") private var freeRoaming = true
    @AppStorage("qpe5g.standalone5G") private var standalone5G = true
    @AppStorage("qpe5g.voNR") private var voNR = true
    @AppStorage("qpe5g.show5GA") private var show5GA = false

    @State private var showRebootTip = false
    @State private var confirmRestore = false
    @State private var confirmLock: Bool?

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                plmnSection
                featureSection
                actionSection
                ipccSection
                logSection
                noteSection
            }
            .navigationTitle("QPE 5G 工具")
            .refreshable { store.refresh(plmn: plmn) }
            .onAppear { store.refresh(plmn: plmn); store.refreshIPCCPrefs() }
            .alert("重启后生效", isPresented: $showRebootTip) {
                Button("好的", role: .cancel) {}
            } message: {
                Text("已写入 overlay。CommCenter 只在开机时读取运营商配置，请**重启手机**；重启后到 设置→蜂窝网络 检查独立5G/VoNR 开关与漫游状态。")
            }
            .alert("确认还原？", isPresented: $confirmRestore) {
                Button("还原备份", role: .destructive) { tryRun { try store.restore() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将把 Overlay 里已备份的原版文件写回，并解除权限锁。")
            }
            .alert(confirmLock == nil ? "" : (confirmLock! ? "锁定 Overlay？" : "解锁 Overlay？"),
                   isPresented: Binding(get: { confirmLock != nil }, set: { if !$0 { confirmLock = nil } })) {
                if let lock = confirmLock {
                    Button(lock ? "锁定" : "解锁", role: lock ? .destructive : .none) {
                        tryRun { try store.setLocked(lock) }
                    }
                    Button("取消", role: .cancel) {}
                }
            } message: {
                Text(confirmLock == true
                     ? "锁定后 CommCenter 重启时无法重写 overlay（保配置）；下次刷 IPCC 或还原前需先解锁。"
                     : "解锁后重启，CommCenter 可能重写 overlay，改动会丢失。")
            }
        }
    }

    // MARK: - 状态卡

    private var statusSection: some View {
        Section {
            LabeledRow("系统版本", store.status.osSupported ? "iOS 27+ ✔" : "不支持（需 iOS 27+）",
                       ok: store.status.osSupported)
            LabeledRow("沙盒逃逸", store.status.escapeUsable ? "可用 ✔" : "不可用",
                       ok: store.status.escapeUsable)
            LabeledRow("Overlay 目录", store.status.overlayReachable
                       ? "可达 ✔" : "不可达",
                       ok: store.status.overlayReachable)
            NavigationLink("高级信息（权限锁 / 备份 / PLMN / App Group）") {
                List {
                    Section("Overlay") {
                        LabeledRow("权限锁", store.status.dirLocked ? "已锁定 \(store.status.dirMode)" : "未锁定", ok: true)
                        LabeledRow("备份份数", "\(store.status.backupCount)", ok: true)
                    }
                    if !store.status.detectedPLMNs.isEmpty {
                        Section("检测到 PLMN") {
                            ForEach(store.status.detectedPLMNs, id: \.self) { p in
                                Text(p)
                            }
                        }
                    }
                    if !store.status.groups.isEmpty {
                        Section("App Group") {
                            ForEach(store.status.groups, id: \.self) { g in
                                Text(g)
                            }
                        }
                    }
                }
                .navigationTitle("高级信息")
            }
        } header: {
            Text("状态")
        }
    }

    // MARK: - PLMN 选择

    private var plmnSection: some View {
        Section {
            Picker("运营商", selection: $plmn) {
                ForEach(OverlayKeys.commonPLMNs, id: \.plmn) { p in
                    Text(p.label).tag(p.plmn)
                }
            }
            if !OverlayKeys.commonPLMNs.contains(where: { $0.plmn == plmn }) {
                TextField("自定义运营商代码（如 46001）", text: $plmn)
                    .keyboardType(.numberPad)
                    .autocorrectionDisabled()
            }
            ForEach(store.status.detectedPLMNs, id: \.self) { p in
                Button("使用手机当前检测到的：\(p)") { plmn = p }
            }
            HStack {
                Button("扫描 Overlay 文件") { store.refresh(plmn: plmn) }
                    .disabled(store.busy)
                Spacer()
                if store.busy { ProgressView() }
            }
            if !store.status.files.isEmpty {
                ForEach(store.status.files) { file in
                    FileRow(file: file) { newValue in
                        toggleSelect(file, newValue)
                    }
                }
            } else if store.status.overlayReachable {
                Text("无 overlay 文件（或尚未扫描）")
                    .foregroundColor(.secondary)
                    .font(.footnote)
            }
        } header: {
            Text("第 1 步 · 选择运营商，扫描文件")
        } footer: {
            Text("先用预设选运营商（46001 = 中国联通），点「扫描 Overlay 文件」列出可改的文件并勾选（一般全选）。eSIM 副卡请点「使用手机当前检测到的」最保险。")
        }
    }

    // MARK: - 特征开关

    private var featureSection: some View {
        Section {
            Toggle(isOn: $freeRoaming) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("免漫游").font(.body.bold())
                    Text("写入 IntlDataRoamingAllowed（国内 PLMN 全表）：不打开数据漫游开关也能漫游上网")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $standalone5G) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("独立 5G（SA）").font(.body.bold())
                    Text("写入 Show5GStandaloneSwitch / Supports5GStandalone / Enable5GStandaloneByDefault")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $voNR) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("5G 高清通话（VoNR）").font(.body.bold())
                    Text("写入 ShowVoNRSwitch / SupportsVoNR / EnableVoNRByDefault")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $show5GA) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("状态栏 5G+（进阶）").font(.body.bold())
                    Text("DataIndicatorOverrideForNRMmwave=NRPlus，NR 载波聚合时显示 5G+；不需要就保持关")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        } header: {
            Text("第 2 步 · 选择要开启的功能")
        }
    }

    // MARK: - 操作

    private var actionSection: some View {
        Section {
            Button {
                tryRun {
                    try store.apply(options: CarrierOptions(
                        freeRoaming: freeRoaming,
                        standalone5G: standalone5G,
                        voNR: voNR,
                        show5GA: show5GA), plmn: plmn)
                    showRebootTip = true
                }
            } label: {
                Text("应用更改（写入所选文件）").frame(maxWidth: .infinity).bold()
            }
            .disabled(store.busy || !store.status.escapeUsable)

            Button("还原备份") { confirmRestore = true }
                .disabled(store.busy || store.status.backupCount == 0)

            Button(confirmLockText) { confirmLock = !store.status.dirLocked }
                .disabled(store.busy || !store.status.overlayReachable)
        } header: {
            Text("第 3 步 · 写入与恢复")
        } footer: {
            Text("写入后必须重启手机才生效；「锁定权限」可防止重启后配置被系统重写。")
        }
    }

    private var confirmLockText: String {
        store.status.dirLocked ? "解锁权限（0755/0644）" : "锁定权限（0555/0444）"
    }

    // MARK: - 副卡省电（锁 IPCC）

    @State private var ipccConfirmLock = false

    private var ipccSection: some View {
        Section {
            if store.ipccPrefs.files.isEmpty {
                Button("检测运营商配置文件") { store.refreshIPCCPrefs() }
                    .disabled(store.busy)
                if store.ipccPrefs.scanned {
                    Text("没找到 com.apple.carrier_*.plist（本机可能只有单卡或结构不同）")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                ForEach(store.ipccPrefs.files) { file in
                    ipccFileRow(file)
                }
                Button(store.ipccPrefs.bundlesLocked ? "解锁 Carrier Bundles（0755）" : "锁定 Carrier Bundles（0555）") {
                    if store.ipccPrefs.bundlesLocked {
                        tryRun { try store.setIPCCBundleLocked(false) }
                    } else {
                        ipccConfirmLock = true
                    }
                }
                .disabled(store.busy)
            }
        } header: {
            Text("副卡省电（锁 IPCC）")
        } footer: {
            Text("原理：锁定 IPCC 后改副卡配置的版本号，让系统不再自动重刷运营商配置，副卡更省电。改「追加英文」若导致主卡无服务，改用「追加数字」。改完重启手机生效。")
        }
        .alert("锁定 Carrier Bundles？", isPresented: $ipccConfirmLock) {
            Button("锁定（0555）", role: .destructive) {
                tryRun { try store.setIPCCBundleLocked(true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("锁定后系统无法重刷 IPCC（省电配置保住）；换卡 / 刷 IPCC 前先解锁。")
        }
    }

    @ViewBuilder
    private func ipccFileRow(_ file: CarrierStore.CarrierPrefsFile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.name).font(.system(size: 12, design: .monospaced))
            if let key = file.versionKey, let v = file.version {
                Text("\(key) = \(v)").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("未找到版本号键").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("追加数字") { tryRun { try store.bumpIPCCVersion(file, mode: "digit") } }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("追加英文") { tryRun { try store.bumpIPCCVersion(file, mode: "letter") } }
                    .buttonStyle(.bordered).controlSize(.small)
                Button("还原") { tryRun { try store.restoreIPCCVersion(file) } }
                    .buttonStyle(.bordered).controlSize(.small)
                Spacer()
                Text("主卡无服务 → 用「追加数字」")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 日志与说明

    private var logSection: some View {
        LogSection(header: "日志")
    }

    private var noteSection: some View {
        Section("说明与风险") {
            Text("生效条件：写入后必须**重启手机**（CommCenter 开机读取 Overlay）。锁权限 0555 可防止重启后 CommCenter 重写配置。")
                .font(.footnote)
            Text("主号与 QPE eSIM 分属不同 overlay；PLMN 填错只会改到另一张卡的配置，改错卡可用「还原备份」恢复。")
                .font(.footnote)
            Text("修改运营商配置有断网/无服务风险，动手前请确认可用「还原备份」或重新刷 IPCC 兜底；风险自负。")
                .font(.footnote).foregroundColor(.red)
        }
    }

    // MARK: - helpers

    private func toggleSelect(_ file: OverlayFile, _ value: Bool) {
        store.setSelected(name: file.name, value)
    }

    private func tryRun(_ body: () throws -> Void) {
        do { try body() } catch {
            log.append("[err] \(error.localizedDescription)")
        }
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String
    let ok: Bool

    init(_ label: String, _ value: String, ok: Bool) {
        self.label = label
        self.value = value
        self.ok = ok
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(ok ? .secondary : .red)
                .font(.footnote)
        }
    }
}

private struct FileRow: View {
    let file: OverlayFile
    let onSelect: (Bool) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 12, design: .monospaced))
                HStack(spacing: 8) {
                    if file.matched {
                        Text("PLMN 匹配").font(.caption2).foregroundColor(.green)
                    }
                    if file.state.freeRoaming { tag("免漫游") }
                    if file.state.standalone5G { tag("独立5G") }
                    if file.state.voNR { tag("VoNR") }
                    if file.state.show5GA { tag("5G+") }
                }
            }
            Spacer()
            Toggle("", isOn: Binding(get: { file.selected }, set: onSelect))
                .labelsHidden()
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.15))
            .cornerRadius(4)
    }
}
