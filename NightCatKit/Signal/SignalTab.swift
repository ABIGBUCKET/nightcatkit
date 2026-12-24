// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

struct SignalTabView: View {
    @StateObject private var store = SecondStore.shared
    @StateObject private var log = LogStore.shared
    @State private var showRespring = false
    @State private var confirmRestore = false
    @State private var alert: AlertMessage?

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    var body: some View {
        NavigationStack {
            List {
                heroSection
                statusSection
                beautifySection
                systemSection
                logSection
                riskSection
            }
            .toolbar(.hidden, for: .navigationBar)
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
            .confirmationDialog("恢复原生状态栏？", isPresented: $confirmRestore, titleVisibility: .visible) {
                Button("恢复原生（删除覆盖档案）", role: .destructive) { doRestore() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除状态栏覆盖档案（含隐藏副卡/主卡与美化），并解除只读。需要重启手机后生效。")            }
        }
    }

    private var heroSection: some View {
        Section {
            NCHeroCard(icon: "rectangle.topthird.inset.filled",
                       title: "状态栏",
                       subtitle: "隐藏主/副卡 · 自定义运营商 / 信号 / 时间 / 电量",
                       badge: store.status.archiveExists ? "已写入覆盖" : "原生",
                       tone: store.status.archiveExists ? .ok : .idle)
        }
    }

    private var statusSection: some View {
        Section("状态") {
            NCStatusRow("系统版本", store.status.osSupported ? "iOS 27+ ✔" : "iOS 27+ 才支持",
                        tone: store.status.osSupported ? .ok : .bad)
            NCStatusRow("沙盒逃逸", store.status.escapeUsable ? "可用" : "未验证",
                        tone: store.status.escapeUsable ? .ok : .warn)
            if store.status.archiveExists {
                let s = store.status.secondary
                // 组合判定：语义隐藏形态（enabled=false / NOSTATUS）→ 本 App 的
                // state.json 记录一致（旧版带名称的隐藏档）→ 其余视为其他工具的覆盖。
                let hideByName = (store.status.appliedAction == "hide" || store.status.appliedAction == "hide-disabled")
                    && s.entryPresent && s.enabled
                    && s.name == store.status.appliedName
                    && store.status.appliedName != nil
                let ours = s.isOurHideProfile || hideByName
                let text: String = {
                    if ours { return "已隐藏" }
                    if s.entryPresent { return "有覆盖（他工具）" }
                    return "有档案（无副卡条目）"
                }()
                NCStatusRow("副卡状态", text, tone: ours ? .ok : (s.entryPresent ? .warn : .idle))
                NCStatusRow("覆盖档案权限",
                            store.status.archiveLocked ? "已锁只读 0444 ✔" : "未锁定（重新应用一次可锁定）",
                            tone: store.status.archiveLocked ? .ok : .warn)
            } else {
                NCStatusRow("副卡状态", "未隐藏（实时）", tone: .idle)
            }
            NCStatusRow("原始备份", store.status.hasBackup ? "有（\(dateText(store.status.backupDate))）" : "无",
                        tone: store.status.hasBackup ? .ok : .idle)
            if store.status.appliedDate != nil {
                NCStatusRow("上次操作", "\(dateText(store.status.appliedDate))", tone: .idle)
            }
        }
    }

    private var beautifySection: some View {
        Section {
            NavigationLink {
                BeautifyView()
            } label: {
                Label("状态栏美化（含隐藏主/副卡）", systemImage: "sparkles")
            }
        } header: {
            Text("状态栏美化")
        } footer: {
            Text("隐藏副卡/主卡、运营商名、信号格数、时间、电量、Wi-Fi、隐藏图标，全部在同一份档案里一次写入；写入后自动锁只读，点「注销」刷新 SpringBoard 即可生效（不用重启）；恢复原生后必须重启手机。")
        }
    }

    private var systemSection: some View {
        Section {
            Button {
                NCHapticLight()
                showRespring = true
            } label: {
                Label("注销（刷新 SpringBoard）", systemImage: "arrow.clockwise.circle.fill")
            }
            Button {
                confirmRestore = true
            } label: {
                Label("恢复原生", systemImage: "arrow.uturn.backward.circle.fill")
            }
            .disabled(store.busy || !store.status.osSupported)
            Button {
                doExportDiagnostics()
            } label: {
                Label("导出覆盖档案（诊断）", systemImage: "stethoscope")
            }
        } header: {
            Text("系统操作")
        } footer: {
            Text("注销（刷新 SpringBoard）用于应用后立即生效（档案已锁只读，含隐藏项也不用重启）；恢复原生 = 删除覆盖档案，之后必须重启手机、不要只注销。导出诊断会把当前档案的原始字节与解析结果复制到剪贴板，发给夜猫排查用。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var logSection: some View {
        LogSection(header: "日志")
    }

    private var riskSection: some View {
        NCNoticeSection(title: "须知与风险", items: [
            "写入会整份替换现有状态栏覆盖档案（原档案自动备份）。「恢复原生」= 删除覆盖档案、回到系统实时状态（副卡空心信号）；若在用 Facet / Nugget 做过其他状态栏美化，删除后也会一并失效。",
            "隐藏只隐藏显示，不关卡、不影响信号与通话；但社区实测隐藏后副卡电话可能无法接听。仍在使用副卡接来电的场景请先评估。",
            "基于 Facet、Erosion、GestaltX（均 GPL-3.0）二次开发，本项目同样以 GPL-3.0 发布。修改前请先备份整机。"
        ])
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
    }

    private func doExportDiagnostics() {
        DispatchQueue.global().async {
            let text = store.exportDiagnostics()
            DispatchQueue.main.async {
                UIPasteboard.general.string = text
                alert = AlertMessage(title: "诊断已复制", text: "覆盖档案诊断信息已复制到剪贴板，粘贴发给夜猫即可。")
            }
        }
    }

    private func doRestore() {
        DispatchQueue.global().async {
            do {
                try store.restore()
                store.refresh()
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "已删除覆盖档案", text: "覆盖档案已删除（旧版 statusBarOverrides 也一并清掉）。\n\n请**立刻重启手机**，不要只点注销：注销时 systemstatusd 会把缓存的旧覆盖写回，看起来像没恢复。重启后副卡即回到原生空心信号。")
                }
            } catch {
                DispatchQueue.main.async {
                    alert = AlertMessage(title: "失败", text: error.localizedDescription)
                }
            }
        }
    }
}
