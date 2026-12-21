// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors

import SwiftUI

struct SoundTabView: View {
    @StateObject private var target = WeChatModel()
    @State private var selectedApp: LaunchArtworkApp = SoundApps.wechat
    @State private var log = LogStore.shared
    @State private var confirmedResolve = false

    var body: some View {
        NavigationStack {
            List {
                statusSection
                targetSection
                actionSection
                logSection
                riskSection
            }
            .navigationTitle("提示音")
            .onAppear { target.resolveApp(selectedApp) }
            .onChange(of: selectedApp) { _ in target.reset(); target.resolveApp(selectedApp) }
            .refreshable {
                if VersionGate.patchedRisk { confirmedResolve = true }
                else { target.resolveApp(selectedApp, force: true) }
            }
            .alert("先确认风险", isPresented: $confirmedResolve) {
                Button("取消", role: .cancel) {}
                Button("继续解析") { target.resolveApp(selectedApp, force: true) }
            } message: {
                Text("当前系统版本在 iOS 27.3 及以上，worse_query 逃逸通道可能已被 Apple 封堵，解析大概率失败。继续尝试不会改动任何文件。")
            }
        }
    }

    private var statusSection: some View {
        Section("状态") {
            statusRow("系统版本", VersionGate.label,
                      ok: VersionGate.supported && !VersionGate.patchedRisk)
            switch target.phase {
            case .idle:
                statusRow("目标容器", "待解析", ok: true)
            case .resolving:
                HStack {
                    Text("目标容器"); Spacer()
                    HStack(spacing: 8) { ProgressView(); Text("解析中（首次最长约 45 秒）").foregroundStyle(Color.secondary) }
                }
            case .ready(let path, let groups):
                statusRow("目标容器", "已定位 ✓", ok: true)
                HStack {
                    Text("容器路径").font(.footnote)
                    Spacer()
                    Text(path).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.secondary).lineLimit(2)
                        .textSelection(.enabled)
                }
                statusRow("App Group", "\(groups) 个", ok: true)
            case .failed(let text):
                VStack(alignment: .leading, spacing: 6) {
                    Text("目标容器").font(.footnote)
                    Text(text).font(.footnote).foregroundStyle(Color.orange)
                }
            }
        }
    }

    private var targetSection: some View {
        Section {
            NavigationLink {
                AppPickerView(selection: $selectedApp)
            } label: {
                HStack {
                    Text("目标 App")
                    Spacer()
                    Text(selectedApp.name).foregroundStyle(Color.secondary)
                }
            }
        } footer: {
            Text("提示音引擎对任意 App 通用（数据容器 Library/Sounds）。默认微信；点按可换成任意第三方 App。")
        }
    }

    private var actionSection: some View {
        Section {
            NavigationLink {
                SoundFilesView(app: selectedApp)
            } label: {
                Label("声音文件（Library/Sounds）", systemImage: "speaker.wave.2.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!isReady)

            NavigationLink {
                NamedOverrideView(app: selectedApp)
            } label: {
                Label("同名覆盖（换内置提示音）", systemImage: "bell.badge.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!isReady)

            NavigationLink {
                RingtonesView()
            } label: {
                Label("系统铃声库（全系统铃声）", systemImage: "music.note.list")
                    .frame(maxWidth: .infinity)
            }
        } header: {
            Text("操作")
        } footer: {
            Text("App 提示音：写目标 App 数据容器 Library/Sounds，写完立即生效，无需注销。系统铃声：写入用户铃声库，设置→声音里全系统可选。")
        }
    }

    private var logSection: some View {
        Section("日志") {
            if log.lines.isEmpty {
                Text("暂无记录").foregroundStyle(Color.secondary)
            } else {
                ForEach(Array(log.lines.suffix(12).reversed()), id: \.self) { line in
                    Text(line).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
    }

    private var riskSection: some View {
        Section("须知") {
            Text("替换原理：在目标 App 沙盒数据容器的 Library/Sounds 写入音频文件（替换现有同名文件或新增同名覆盖），不改动安装包，不修改密封系统卷上的文件。原文件自动备份为同名 .bak，可一键还原。")
                .font(.footnote).foregroundStyle(Color.secondary)
            Text("App 更新后可能重置提示音文件；重新写入或还原即可。备份文件随 App 容器存在，卸载会一并丢失。")
                .font(.footnote).foregroundStyle(Color.secondary)
            Text("逃逸通道实测支持 iOS 27.0 – 27.3 beta 1；Apple 已在 27.3 beta 2 (24C5049d+) 封堵，请勿升级。")
                .font(.footnote).foregroundStyle(Color.secondary)
            Text("基于 Facet、Erosion、GestaltX（均 GPL-3.0）二次开发，本项目同样以 GPL-3.0 发布。修改前请先备份整机。")
                .font(.footnote).foregroundStyle(Color.secondary)
        }
    }

    private var isReady: Bool {
        if case .ready = target.phase { return true }
        return false
    }

    private func statusRow(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(ok ? Color.secondary : Color.orange)
        }
    }
}
