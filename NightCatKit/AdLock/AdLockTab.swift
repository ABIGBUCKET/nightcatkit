// SPDX-License-Identifier: GPL-3.0-only
//
//  AdLockTab.swift
//  开屏广告锁死页：扫描 → 命中列表 → 锁死/恢复/白名单。

import SwiftUI
import UIKit

struct AdLockTabView: View {
    @StateObject private var store = AdLockStore.shared
    @ObservedObject private var log = LogStore.shared
    @State private var customPathInput = ""

    var body: some View {
        NavigationStack {
            List {
                statusSection
                scanSection
                if !store.hits.isEmpty { hitsSection }
                if !store.hits.isEmpty { bulkSection }
                customSection
                diagSection
                logSection
                noteSection
            }
            .navigationTitle("去广告")
        }
    }

    private var customSection: some View {
        Section {

            TextField("/private/var/mobile/… 下的广告缓存绝对路径", text: $customPathInput)
                .font(.footnote)
                .autocorrectionDisabled()
            Button {
                store.addCustomPath(customPathInput)
                customPathInput = ""
            } label: {
                Label("添加自定义路径", systemImage: "plus.circle.fill")
            }
            .disabled(customPathInput.trimmingCharacters(in: .whitespaces).isEmpty)
            ForEach(store.customPaths, id: \.self) { path in
                HStack {
                    Text(path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) {
                        store.removeCustomPath(path)
                    } label: {
                        Image(systemName: "trash")
                    }.buttonStyle(.borderless)
                }
            }
        } header: {
            Text("自定义规则（选填）")
        } footer: {
            Text("规则表没覆盖的 App 自己加：填广告缓存目录/文件的完整路径（在文件管理器里长按可复制路径），扫描时会一并检查并支持锁死。")
        }
    }

    private var diagSection: some View {
        Section {
            Button {
                store.diagnoseWatchApps()
            } label: {
                Label("诊断全部 App 的缓存目录", systemImage: "stethoscope")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(store.busy)
            if !store.diagnoseText.isEmpty {
                Button {
                    UIPasteboard.general.string = store.diagnoseText
                } label: {
                    Label("复制诊断结果（\(store.diagnoseText.count) 字符）", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } header: {
            Text("诊断（只读，枚举全部 App 补广告规则）")
        } footer: {
            Text("只列出各 App 容器里的目录/文件名（不清空、不改权限）。复制后发给夜猫，用来定位还没被规则覆盖的开屏广告缓存。")
        }
    }

    private var statusSection: some View {
        Section("状态") {
            row("沙盒逃逸", store.escapeUsable ? "可用 ✔" : "待扫描验证", ok: store.escapeUsable)
            row("已扫描容器", store.scannedContainers == 0 ? "—" : "\(store.scannedContainers) 个", ok: true)
            row("命中项", store.hits.isEmpty ? "—" : "\(store.hits.count) 项", ok: true)
            row("已锁死记录", store.lockedCount == 0 ? "无" : "\(store.lockedCount) 项", ok: store.lockedCount == 0)
            Toggle(isOn: $store.lockRiskyTargets) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许锁死高风险目标").font(.footnote)
                    Text("开启后，已知会闪退的目标也会被锁死；默认只清空不锁。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var scanSection: some View {
        Section {
            Button {
                store.scan()
            } label: {
                Label("扫描全机容器", systemImage: "magnifyingglass.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.busy)

            Button {
                store.lockAll()
            } label: {
                Label("全部锁死（跳过白名单/风险）", systemImage: "lock.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.busy || store.hits.isEmpty)

            Button {
                store.restoreAll()
            } label: {
                Label("恢复全部读写权限（按已锁死记录）", systemImage: "lock.open.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.busy || (store.hits.isEmpty && store.lockedCount == 0))
        } footer: {
            if let err = store.lastScanError {
                Text("扫描错误：\(err)").foregroundStyle(.red)
            } else if store.busy {
                Text(store.progressText.isEmpty ? "正在扫描…" : store.progressText)
            } else {
                Text("扫描会枚举全部 App / AppGroup 数据容器（约 300+ 个），需要一两分钟，请耐心等待。")
            }
        }
    }

    private var riskyHits: [AdHit] { store.hits.filter { $0.rule.risky } }
    private var normalHits: [AdHit] { store.hits.filter { !$0.rule.risky } }

    private var hitsSection: some View {
        Group {
            if !riskyHits.isEmpty {
                Section {
                    ForEach(riskyHits) { hit in hitRow(hit) }
                } header: {
                    Label("高风险 \(riskyHits.count) 项 · 锁死可能致目标 App 闪退", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } footer: {
                    Text("以上目标已知锁死会让对应 App 启动闪退，默认只「清空（不锁）」。决定要锁时，再点该项的「清空并锁死」，或在「状态」里开「允许锁死高风险目标」一次性放行。")
                }
            }
            if !normalHits.isEmpty {
                Section("命中列表（\(normalHits.count)）") {
                    ForEach(normalHits) { hit in hitRow(hit) }
                }
            }
        }
    }

    @ViewBuilder
    private func hitRow(_ hit: AdHit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(hit.label).font(.subheadline.bold())
                Spacer()
                if hit.rule.risky {
                    Text("闪退风险").font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.15)).cornerRadius(4)
                }
                if hit.locked {
                    Text("已锁死 \(hit.mode)").font(.caption2).foregroundStyle(.green)
                } else if hit.exists {
                    Text("可清空 · \(byteText(hit.sizeBytes))").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text("\(hit.containerKind) \(hit.containerName)").font(.caption).foregroundStyle(.secondary)
            Text(hit.relativePath).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            if hit.exists {
                HStack {
                    if hit.locked {
                        Button("恢复") { store.restore(hit) }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else {
                        if hit.rule.risky && !store.lockRiskyTargets {
                            Button("仅清空（防闪退）") { store.clear(hit) }
                                .buttonStyle(.bordered).controlSize(.small)
                        } else {
                            Button(hit.rule.isConfig ? "截断并锁死" : "清空并锁死") { store.lock(hit) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    Spacer()
                    Text(hit.rule.isConfig ? "配置文件 → 截断 0 字节 + 0444" : "目录 → 清空 + 0555 + 哨兵")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text("恢复 = 解除只读权限（已清空的内容由 App 自行重建；重启 App 后生效）")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .swipeActions(edge: .trailing) {
            if hit.containerKind == "App" {
                if store.whitelistedBundles.contains(hit.containerID) {
                    Button("移出白名单") {
                        var w = store.whitelistedBundles
                        w.remove(hit.containerID)
                        store.whitelistedBundles = w
                        store.objectWillChange.send()
                    }.tint(.orange)
                } else {
                    Button("白名单") {
                        var w = store.whitelistedBundles
                        w.insert(hit.containerID)
                        store.whitelistedBundles = w
                        store.objectWillChange.send()
                    }.tint(.blue)
                }
            }
        }
    }

    private var bulkSection: some View {
        Section {
            Text("白名单 App：\(store.whitelistedBundles.isEmpty ? "无" : store.whitelistedBundles.joined(separator: ", "))")
                .font(.footnote).foregroundStyle(.secondary)
        } footer: {
            Text("在命中项上左滑可把所属 App 加入/移出白名单；白名单内的目标在「全部锁死」时会被跳过。")
        }
    }

    private var logSection: some View {
        LogSection(header: "日志")
    }

    private var noteSection: some View {
        Section("须知") {
            Text("锁死原理：清空开屏广告缓存目录并设为只读（目录 0555 / 配置文件 0444），同时写入防重建哨兵文件。广告 SDK 冷启动无缓存可用且无法重新写入，开屏广告即被跳过。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("只能拦截写入本地缓存的开屏广告；服务端实时下发或内存直载的开屏无效，可配合代理工具的去广告规则一并拦截。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("少数 App 锁死开屏目录会触发启动闪退，这类目标默认只清空不锁（可单独恢复或开启高风险开关）。锁死后目标 App 更新或重装会重建缓存，重扫再锁即可。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("机制源自 Erosion（GPL-3.0）的开屏广告缓存锁死模块；本项目同样以 GPL-3.0 发布。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(ok ? Color.secondary : Color.orange).font(.footnote)
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
