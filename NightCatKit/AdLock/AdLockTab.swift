// SPDX-License-Identifier: GPL-3.0-only
//
//  AdLockTab.swift
//  开屏广告锁死页：扫描 → 命中列表 → 锁死/恢复/白名单。

import SwiftUI

struct AdLockTabView: View {
    @StateObject private var store = AdLockStore.shared
    @ObservedObject private var log = LogStore.shared

    var body: some View {
        NavigationStack {
            List {
                statusSection
                scanSection
                if !store.hits.isEmpty { hitsSection }
                if !store.hits.isEmpty { bulkSection }
                logSection
                noteSection
            }
            .navigationTitle("去广告")
        }
    }

    private var statusSection: some View {
        Section("状态") {
            row("沙盒逃逸", store.escapeUsable ? "可用 ✔" : "待扫描验证", ok: store.escapeUsable)
            row("已扫描容器", store.scannedContainers == 0 ? "—" : "\(store.scannedContainers) 个", ok: true)
            row("命中项", store.hits.isEmpty ? "—" : "\(store.hits.count) 项", ok: true)
            row("锁死高风险目标", store.lockRiskyTargets ? "开（已知会闪退的目标也锁）" : "关（默认，只清空不锁）", ok: !store.lockRiskyTargets)
            Toggle("允许锁死高风险目标", isOn: $store.lockRiskyTargets)
                .font(.footnote)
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
                Label("恢复全部读写权限", systemImage: "lock.open.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.busy || store.hits.isEmpty)
        } footer: {
            if let err = store.lastScanError {
                Text("扫描错误：\(err)").foregroundStyle(.red)
            } else {
                Text("首次扫描会用 csstore 快速映射引擎枚举全部 App / AppGroup 容器，约几秒到几十秒。")
            }
        }
    }

    private var hitsSection: some View {
        Section("命中列表（\(store.hits.count)）") {
            ForEach(store.hits) { hit in
                hitRow(hit)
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
        Section("日志") {
            if log.lines.isEmpty {
                Text("暂无记录").foregroundStyle(.secondary)
            } else {
                ForEach(Array(log.lines.suffix(12).reversed()), id: \.self) { line in
                    Text(line).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
        }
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
