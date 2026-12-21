// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

struct SignalTabView: View {
    @StateObject private var store = SecondStore.shared
    @StateObject private var log = LogStore.shared
    @State private var showRespring = false
    @State private var alert: AlertMessage?

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                beautifySection
                actionSection
                logSection
                riskSection
            }
            .navigationTitle("状态栏")
            .onAppear { Task.detached { store.refresh() } }
            .refreshable { store.refresh() }
            .sheet(isPresented: $showRespring) { NeoSpringView() }
            .alert(alert?.title ?? "", isPresented: Binding(
                get: { alert != nil },
                set: { if !$0 { alert = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alert?.text ?? "")
            }
        }
    }

    private var statusSection: some View {
        Section("状态") {
            statusRow("系统版本", store.status.osSupported ? "iOS 27+ ✓" : "iOS 27+ 才支持（当前不支持）",
                      ok: store.status.osSupported)
            statusRow("沙盒逃逸", store.status.escapeUsable ? "可用" : "未验证",
                      ok: store.status.escapeUsable)
            if store.status.archiveExists {
                let s = store.status.secondary
                let text: String = {
                    if s.isOurHideProfile { return "副卡已隐藏（本 App 档案）" }
                    if s.entryPresent { return "存在副卡覆盖\(s.name.map { "（名称：\($0)）" } ?? "")（可能来自其他工具）" }
                    return "存在覆盖档案（无副卡条目）"
                }()
                statusRow("覆盖档案", text, ok: s.isOurHideProfile)
            } else {
                statusRow("覆盖档案", "无（状态栏全实时）", ok: true)
            }
            statusRow("原始备份", store.status.hasBackup ? "有（\(dateText(store.status.backupDate))）" : "无", ok: true)
            if store.status.appliedDate != nil {
                statusRow("上次操作", "\(dateText(store.status.appliedDate))", ok: true)
            }
        }
    }

    private var beautifySection: some View {
        Section {
            NavigationLink {
                BeautifyView()
            } label: {
                Label("美化编辑器", systemImage: "sparkles")
            }
        } header: {
            Text("状态栏美化")
        } footer: {
            Text("运营商名 / 信号格数 / 时间 / 电量 / Wi-Fi / 隐藏图标，写完注销生效。")
        }
    }

    private var actionSection: some View {
        Section {
            Button {
                doHide()
            } label: {
                Label(store.status.secondary.isOurHideProfile ? "重新写入隐藏档案" : "隐藏副卡信号",
                      systemImage: "eye.slash.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(store.busy || !store.status.osSupported)

            Button {
                doRestore()
            } label: {
                Label("恢复原生", systemImage: "arrow.uturn.backward.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.busy || !store.status.osSupported)

            Button {
                showRespring = true
            } label: {
                Label("注销（刷新 SpringBoard）", systemImage: "arrow.clockwise.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } header: {
            Text("操作")
        } footer: {
            Text("写入 / 恢复后必须注销（或重启）才生效：SpringBoard 只在启动时读取一次覆盖档案。")
        }
    }

    private var logSection: some View {
        Section("日志（最近 60 条）") {
            if log.lines.isEmpty {
                Text("暂无记录").foregroundStyle(.secondary)
            } else {
                ForEach(Array(log.lines.suffix(60).reversed()), id: \.self) { line in
                    Text(line).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button {
                    UIPasteboard.general.string = log.lines.joined(separator: "\n")
                } label: {
                    Label("复制全部日志（诊断用）", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var riskSection: some View {
        Section("须知") {
            Text("写入会整份替换现有状态栏覆盖档案（原档案自动备份，可一键还原）。如果你在用 Facet / Nugget 等工具做过其他状态栏自定义，恢复时会一并还原。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("副卡被隐藏后，控制中心与通话界面里的副卡状态也会一并弱化；社区实测隐藏后副卡电话可能无法接听。仍在使用副卡接来电的场景请先评估。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("基于 Facet、Erosion、GestaltX（均 GPL-3.0）二次开发，本项目同样以 GPL-3.0 发布。修改前请先备份整机。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func statusRow(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(ok ? Color.secondary : Color.orange)
        }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    private func doHide() {
        DispatchQueue.global().async {
            do {
                try store.hide()
                store.refresh()
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "已写入", text: "副卡隐藏档案已写入。点「注销」刷新 SpringBoard 后生效。")
                }
            } catch {
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "失败", text: error.localizedDescription)
                }
            }
        }
    }

    private func doRestore() {
        DispatchQueue.global().async {
            do {
                try store.restore()
                store.refresh()
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "已还原", text: "原生状态已恢复。点「注销」刷新 SpringBoard 后生效。")
                }
            } catch {
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "失败", text: error.localizedDescription)
                }
            }
        }
    }
}
