// SPDX-License-Identifier: GPL-3.0-only
//
//  FiveGTab.swift
//  QPE 5G 工具主界面（v1.6：一键化，手动选项全部收进「高级选项」）。
//

import SwiftUI

struct FiveGTabView: View {
    @StateObject private var store = CarrierStore.shared
    @ObservedObject private var log = LogStore.shared

    @AppStorage("qpe5g.plmn") private var plmn = "46001"
    @State private var showRebootTip = false
    @State private var tipText = ""

    /// 实际使用的 PLMN：已保存的默认值（46001）匹配不上 overlay 文件时，
    /// 自动改用手机当前检测到的运营商代码。
    private var effectivePLMN: String {
        if !plmn.isEmpty, store.status.files.contains(where: { $0.matched }) { return plmn }
        if let d = store.status.detectedPLMNs.first, !d.isEmpty { return d }
        return plmn.isEmpty ? "46001" : plmn
    }

    private var plmnLabel: String {
        let p = effectivePLMN
        if let hit = OverlayKeys.commonPLMNs.first(where: { $0.plmn == p }) { return "\(hit.label)（\(p)）" }
        return "自定义运营商 \(p)"
    }

    var body: some View {
        NavigationStack {
            Form {
                heroSection
                statusSection
                checkupSection
                oneClickSection
                advancedSection
                logSection
                noteSection
            }
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { store.refresh(plmn: plmn) }
            .onAppear {
                store.refresh(plmn: plmn)
                store.refreshIPCCPrefs()
            }
            .alert("已写入，重启手机生效", isPresented: $showRebootTip) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(tipText)
            }
        }
    }

    // MARK: - 顶部品牌卡

    private var heroSection: some View {
        Section {
            NCHeroCard(icon: "antenna.radiowaves.left.and.right",
                       title: "QPE 5G",
                       subtitle: "独立 5G · 免漫游 · VoNR 一键写入",
                       badge: store.status.escapeUsable ? "可用" : "不可用",
                       tone: store.status.escapeUsable ? .ok : .bad)
        }
    }

    // MARK: - 状态卡（只留 3 行）

    private var statusSection: some View {
        Section {
            NCStatusRow("系统版本", store.status.osSupported ? "iOS 27+ ✔" : "不支持（需 iOS 27+）",
                        tone: store.status.osSupported ? .ok : .bad)
            NCStatusRow("沙盒逃逸", store.status.escapeUsable ? "可用 ✔" : "不可用",
                        tone: store.status.escapeUsable ? .ok : .bad)
            NCStatusRow("Overlay 目录", store.status.overlayReachable ? "可达 ✔" : "不可达",
                        tone: store.status.overlayReachable ? .ok : .bad)
        } header: {
            Text("状态")
        } footer: {
            if !store.status.osSupported {
                Text("本工具只支持 iOS 27 及以上。").foregroundStyle(.red)
            } else if !store.status.escapeUsable {
                Text("沙盒逃逸不可用：请确认用 SideStore / AltStore / Feather 侧载且签名保留了 group.com.nightcat.kit。").foregroundStyle(.red)
            }
        }
    }

    // MARK: - 5G 体检（回读配置是否已写入）

    private var checkupSection: some View {
        let files = store.status.files
        let anyStandalone = files.contains { $0.state.standalone5G }
        let anyRoaming = files.contains { $0.state.freeRoaming }
        let anyVoNR = files.contains { $0.state.voNR }
        let scanned = !files.isEmpty
        return Section {
            NCStatusRow("独立 5G（SA）",
                        !scanned ? "未检测" : (anyStandalone ? "已写入 ✔" : "未写入"),
                        tone: !scanned ? .idle : (anyStandalone ? .ok : .warn))
            NCStatusRow("免漫游",
                        !scanned ? "未检测" : (anyRoaming ? "已写入 ✔" : "未写入"),
                        tone: !scanned ? .idle : (anyRoaming ? .ok : .warn))
            NCStatusRow("5G 高清通话（VoNR）",
                        !scanned ? "未检测" : (anyVoNR ? "已写入 ✔" : "未写入"),
                        tone: !scanned ? .idle : (anyVoNR ? .ok : .warn))
            NCStatusRow("Overlay 目录", store.status.overlayReachable ? "可达 ✔" : "不可达",
                        tone: store.status.overlayReachable ? .ok : .bad)
            NCStatusRow("已备份份数", "\(store.status.backupCount) 份",
                        tone: store.status.backupCount > 0 ? .ok : .idle)
        } header: {
            Text("5G 体检（回读配置）")
        } footer: {
            Text("只反映 overlay 里对应键位是否已写入；是否真正生效要重启后到 设置→蜂窝网络→蜂窝数据选项 查看「独立 5G」开关。未写入就点下面「一键开启」。")
        }
    }

    // MARK: - 一键开启 5G + 副卡省电

    private var oneClickSection: some View {
        Section {
            Button {
                runOneClick()
            } label: {
                Label("一键开启 5G + 副卡省电", systemImage: "antenna.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
                    .bold()
            }
            .buttonStyle(.borderedProminent)
            .tint(NCTheme.accent)
            .controlSize(.large)
            .disabled(store.busy || !store.status.escapeUsable)

            if store.busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在写入并锁定…").font(.footnote).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("运营商：\(plmnLabel)").font(.footnote.weight(.medium))
                Text("① 写入 5G 配置（独立 5G / VoNR / 免漫游）  ② 副卡省电（版本号 + 锁 Carrier Bundles）")
                    .font(.caption).foregroundStyle(.secondary)
                Text("写完后重启手机 → 设置 → 蜂窝网络 → 蜂窝数据选项 → 打开「独立 5G」。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(store.ipccPrefs.files.isEmpty
                     ? "省电检测：还没读到运营商配置（缺省自动跳过）"
                     : "省电检测：\(store.ipccPrefs.files.count) 份配置 · \(store.ipccPrefs.bundlesLocked ? "已锁定 0555" : "未锁定")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        } header: {
            Text("一键优化")
        }
    }

    // MARK: - 高级选项入口

    private var advancedSection: some View {
        Section {
            NavigationLink {
                FiveGAdvancedView()
            } label: {
                Label("高级选项（手动设置 / 还原 / 权限锁）", systemImage: "gearshape")
            }
        } footer: {
            Text("平时不用进：手动选运营商、勾文件、调开关、恢复备份、锁 Overlay、逐份改写 IPCC 都在里面。")
        }
    }

    // MARK: - 日志与风险

    private var logSection: some View {
        LogSection(header: "日志")
    }

    private var noteSection: some View {
        NCNoticeSection(title: "须知与风险", items: [
            "所有 5G 改动写入后都要重启手机才生效（CommCenter 只在开机时读取配置）。",
            "「一键开启」按顺序做完两件事：① 写 5G 配置（独立 5G 开 · VoNR 开 · 免漫游开 · 状态栏 5G+ 关）② 副卡省电（配置版本号追加英文 + 锁 Carrier Bundles 0555）。",
            "若重启后主卡无服务：进「高级选项」把配置改「追加数字」或还原。",
            "修改运营商配置有断网 / 无服务风险；写之前会自动备份，可进「高级选项」点「还原备份」恢复。风险自负。"
        ])
    }

    // MARK: - 一键动作

    private func runOneClick() {
        let target = effectivePLMN
        if target != plmn { plmn = target }
        do {
            let sum = try store.applyAllInOne(plmn: target)
            var lines: [String] = []
            lines.append("① 5G 配置：已写入 \(sum.filesWritten) 个 Overlay 文件（运营商 \(target)）。")
            if sum.ipccLocked {
                lines.append("② 副卡省电：改写 \(sum.ipccBumped)/\(sum.ipccFiles) 份配置，Carrier Bundles 已锁定 0555。")
            } else {
                lines.append("② 副卡省电：\(sum.notes.last ?? "未执行")。")
            }
            if !sum.ipccLocked, sum.notes.count > 1 { lines.append(sum.notes.dropLast().joined(separator: "；")) }
            lines.append("\n现在请重启手机（设置→通用→关机再开机）。重启后到 设置 → 蜂窝网络 → 蜂窝数据选项 打开「独立 5G」。若主卡无服务：进高级选项改「追加数字」或还原。")
            tipText = lines.joined(separator: "\n")
            showRebootTip = true
        } catch {
            log.append("[err] \(error.localizedDescription)")
            tipText = "一键执行失败：\(error.localizedDescription)\n\n可以重新打开本页再试，或进「高级选项」手动操作。"
            showRebootTip = true
        }
    }
}

// MARK: - 高级选项（原手动界面）

struct FiveGAdvancedView: View {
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
    @State private var ipccConfirmLock = false

    var body: some View {
        Form {
            infoSection
            plmnSection
            actionSection
            ipccSection
            noteSection
        }
        .navigationTitle("高级选项")
        .refreshable { store.refresh(plmn: plmn) }
        .onAppear { store.refresh(plmn: plmn); store.refreshIPCCPrefs() }
        .alert("重启后生效", isPresented: $showRebootTip) {
            Button("好的", role: .cancel) {}
        } message: {
            Text("已写入 Overlay。CommCenter 只在开机时读取运营商配置，请**重启手机**；重启后到 设置 → 蜂窝网络 检查独立 5G / VoNR 开关。")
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
        .alert("锁定 Carrier Bundles？", isPresented: $ipccConfirmLock) {
            Button("锁定（0555）", role: .destructive) {
                tryRun { try store.setIPCCBundleLocked(true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("锁定后系统无法重刷 IPCC（省电配置保住）；换卡 / 刷 IPCC 前先解锁。")
        }
    }

    // MARK: 信息（原高级信息子页）

    private var infoSection: some View {
        Section("Overlay 信息") {
            LabeledRow("权限锁", store.status.dirLocked ? "已锁定 \(store.status.dirMode)" : "未锁定", ok: true)
            LabeledRow("备份份数", "\(store.status.backupCount)", ok: true)
            if !store.status.detectedPLMNs.isEmpty {
                LabeledRow("检测到 PLMN", store.status.detectedPLMNs.joined(separator: " / "), ok: true)
            }
            if !store.status.groups.isEmpty {
                Text("App Group：\(store.status.groups.joined(separator: ", "))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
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

            Toggle(isOn: $freeRoaming) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("免漫游").font(.body.bold())
                    Text("不打开数据漫游开关也能漫游上网")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $standalone5G) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("独立 5G（SA）").font(.body.bold())
                    Text("给这张卡开 5G：设置 → 蜂窝网络 → 蜂窝数据选项里出现「独立 5G」开关")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $voNR) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("5G 高清通话（VoNR）").font(.body.bold())
                    Text("5G 下直接打高清电话，不用回落 4G")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle(isOn: $show5GA) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("状态栏显示 5G+（进阶）").font(.body.bold())
                    Text("NR 载波聚合时状态栏显示 5G+；不需要就保持关")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        } header: {
            Text("运营商与功能（手动）")
        } footer: {
            Text("选运营商（46001 = 中国联通）→ 扫描 → 勾选文件（文件名里的号码就是卡对应的运营商）→ 开功能 → 下面点「应用更改」。eSIM 副卡请点「使用手机当前检测到的」最保险。改完重启手机生效。")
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
            .buttonStyle(.borderedProminent)
            .tint(NCTheme.accent)
            .disabled(store.busy || !store.status.escapeUsable)

            Button {
                tryRun { try store.restore(); showRebootTip = true }
            } label: {
                Text("还原备份（写回原版 Overlay）").frame(maxWidth: .infinity)
            }
            .disabled(store.busy || store.status.backupCount == 0)

            Button(confirmLockText) { confirmLock = !store.status.dirLocked }
                .disabled(store.busy || !store.status.overlayReachable)
        } header: {
            Text("写入与恢复")
        } footer: {
            Text("写入后必须重启手机才生效；「锁定权限」可防止重启后配置被系统重写。")
        }
    }

    private var confirmLockText: String {
        store.status.dirLocked ? "解锁 Overlay 权限（0755/0644）" : "锁定 Overlay 权限（0555/0444）"
    }

    // MARK: - 副卡省电（逐份手动）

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
            Text("副卡省电（逐份手动）")
        } footer: {
            Text("每份配置可单独：追加英文（推荐）/ 追加数字 / 还原版本号。「锁定 Carrier Bundles」防系统重刷 IPCC；改完重启手机生效。")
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

    // MARK: - 说明

    private var noteSection: some View {
        NCNoticeSection(title: "说明与风险", items: [
            "主号与 QPE eSIM 分属不同 overlay；PLMN 填错只会改到另一张卡的配置，改错卡可用「还原备份」恢复。",
            "修改运营商配置有断网/无服务风险，动手前请确认可用「还原备份」或重新刷 IPCC 兜底；风险自负。"
        ])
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
        NCStatusRow(label, value, tone: ok ? .ok : .bad)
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
