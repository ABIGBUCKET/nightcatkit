// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors

import SwiftUI

struct SoundTabView: View {
    @StateObject private var wechat = WeChatModel()
    @StateObject private var log = LogStore.shared
    @State private var confirmedResolve = false

    var body: some View {
        NavigationStack {
            List {
                statusSection
                actionSection
                logSection
                riskSection
            }
            .navigationTitle("微信提示音")
            .onAppear { wechat.resolve() }
            .refreshable {
                if VersionGate.patchedRisk { confirmedResolve = true }
                else { wechat.resolve(force: true) }
            }
            .alert("先确认风险", isPresented: $confirmedResolve) {
                Button("取消", role: .cancel) {}
                Button("继续解析") { wechat.resolve(force: true) }
            } message: {
                Text("当前系统版本在 iOS 27.3 及以上，worse_query 逃逸通道可能已被 Apple 封堵，解析大概率失败。继续尝试不会改动任何文件。")
            }
        }
    }

    private var statusSection: some View {
        Section("状态") {
            statusRow("系统版本", VersionGate.label,
                      ok: VersionGate.supported && !VersionGate.patchedRisk)
            switch wechat.phase {
            case .idle:
                statusRow("微信容器", "待解析", ok: true)
            case .resolving:
                HStack {
                    Text("微信容器"); Spacer()
                    HStack(spacing: 8) { ProgressView(); Text("解析中（首次最长约 45 秒）").foregroundStyle(.secondary) }
                }
            case .ready(let path, let groups):
                statusRow("微信容器", "已定位 ✓", ok: true)
                HStack {
                    Text("容器路径").font(.footnote)
                    Spacer()
                    Text(path).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(2)
                        .textSelection(.enabled)
                }
                statusRow("App Group", "\(groups) 个", ok: true)
            case .failed(let text):
                VStack(alignment: .leading, spacing: 6) {
                    Text("微信容器").font(.footnote)
                    Text(text).font(.footnote).foregroundStyle(.orange)
                }
            }
        }
    }

    private var actionSection: some View {
        Section {
            NavigationLink {
                SoundFilesView(app: SoundApps.wechat)
            } label: {
                Label("声音文件（Library/Sounds）", systemImage: "speaker.wave.2.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!isReady)

            NavigationLink {
                NamedOverrideView(app: SoundApps.wechat)
            } label: {
                Label("同名覆盖（换内置提示音）", systemImage: "bell.badge.fill")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!isReady)
        } header: {
            Text("操作")
        } footer: {
            Text("写入 / 还原立即生效（新消息到达时按新文件播放），无需注销。若微信正在前台缓存提示音，完全退出微信再收消息即可。")
        }
    }

    private var logSection: some View {
        Section("日志") {
            if log.lines.isEmpty {
                Text("暂无记录").foregroundStyle(.secondary)
            } else {
                ForEach(Array(log.lines.suffix(12).reversed()), id: \.self) { line in
                    Text(line).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var riskSection: some View {
        Section("须知") {
            Text("替换原理：在微信沙盒数据容器的 Library/Sounds 写入音频文件（替换现有同名文件或新增同名覆盖），不改动微信安装包，不修改任何系统文件。原文件自动备份为同名 .bak，可一键还原。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("微信更新后可能重置提示音文件；重新写入或还原即可。备份文件随微信容器存在，卸载微信会一并丢失。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("逃逸通道实测支持 iOS 27.0 – 27.3 beta 1；Apple 已在 27.3 beta 2 (24C5049d+) 封堵，请勿升级。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("基于 Facet、Erosion、GestaltX（均 GPL-3.0）二次开发，本项目同样以 GPL-3.0 发布。修改前请先备份整机。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var isReady: Bool {
        if case .ready = wechat.phase { return true }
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
