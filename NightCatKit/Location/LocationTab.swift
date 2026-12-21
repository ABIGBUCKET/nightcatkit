// SPDX-License-Identifier: GPL-3.0-only
//
//  LocationTab.swift
//  虚拟定位页：定点 / GPX 航线 / 注入状态 / 设置。

import SwiftUI
import CoreLocation
import UniformTypeIdentifiers

struct LocationTabView: View {
    @StateObject private var store = LocationStore()
    @ObservedObject private var log = LogStore.shared
    @State private var showGPXPicker = false
    @State private var showFavoriteNameAlert = false
    @State private var favoriteName = ""

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                modeSection
                parameterSection
                favoritesSection
                routeSection
                settingsSection
                controlSection
                logSection
                noteSection
            }
            .navigationTitle("虚拟定位")
            .alert("收藏当前坐标", isPresented: $showFavoriteNameAlert) {
                TextField("名称（可留空自动取坐标）", text: $favoriteName)
                Button("收藏") {
                    store.addFavorite(name: favoriteName)
                    favoriteName = ""
                }
                Button("取消", role: .cancel) { favoriteName = "" }
            } message: {
                Text("收藏定点表单里当前的经纬度。")
            }
            .fileImporter(isPresented: $showGPXPicker,
                          allowedContentTypes: [UTType.xml, UTType("com.topografix.gpx")].compactMap { $0 },
                          allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let scoped = url.startAccessingSecurityScopedResource()
                    store.loadRoute(from: url)
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
            }
        }
    }

    private var statusSection: some View {
        Section("状态") {
            row("注入状态", phaseText, ok: phaseOK)
            row("iAP2 链路", store.linkStatus, ok: store.phase == .ready || store.phase == .injecting)
            if store.phase == .injecting {
                row("已注入帧", "\(store.injectedFrames)", ok: true)
                if let last = store.lastInjected {
                    row("最近一帧", Self.timeText(last), ok: true)
                }
            }
            if store.mode == .route, store.routeTotalMeters > 0 {
                ProgressView(value: min(1, store.routeProgress / store.routeTotalMeters))
                Text("航线进度 \(Int(store.routeProgress)) / \(Int(store.routeTotalMeters)) m")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var modeSection: some View {
        Section("模式") {
            Picker("模式", selection: $store.mode) {
                ForEach(LocationStore.Mode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isBusy)
        }
    }

    private var parameterSection: some View {
        Section(store.mode == .fixed ? "定点参数" : "航线速度") {
            if store.mode == .fixed {
                HStack {
                    Text("纬度")
                    TextField("39.90923", text: $store.latitude)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("经度")
                    TextField("116.397428", text: $store.longitude)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                }
                Toggle("输入为 GCJ-02（国内地图坐标）", isOn: $store.gcj02Input)
                    .font(.footnote)
            } else {
                HStack {
                    Text("速度")
                    Slider(value: $store.speedMps, in: 0.5...25, step: 0.5)
                    Text(String(format: "%.1f m/s", store.speedMps)).monospacedDigit()
                }
                Toggle("到终点后循环", isOn: $store.loopRoute)
            }
        }
    }

    private var favoritesSection: some View {
        Section {
            ForEach(store.favorites, id: \.name) { fav in
                Button {
                    store.applyFavorite(fav)
                } label: {
                    HStack {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(Color.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fav.name).foregroundStyle(Color.primary)
                            Text("\(fav.latitude), \(fav.longitude)\(fav.gcj02 ? "（GCJ-02）" : "")")
                                .font(.caption2).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
            .onDelete { indexSet in
                for index in indexSet { store.removeFavorite(store.favorites[index]) }
            }
            Button {
                showFavoriteNameAlert = true
            } label: {
                Label("收藏当前坐标", systemImage: "star")
            }
            .disabled(store.mode != .fixed)
        } footer: {
            Text("点按条目应用并切到定点模式；左滑删除；收藏的是定点表单里当前的经纬度。")
        }
    }

    private var routeSection: some View {
        Section {
            Button {
                showGPXPicker = true
            } label: {
                Label("导入 GPX 航线", systemImage: "square.and.arrow.down")
            }
            .disabled(isBusy || store.mode != .route)
        } footer: {
            Text("GPX 航线用 trkpt/rtept 航点按直线段插值推进；等速回放，可选循环。")
        }
    }

    private var settingsSection: some View {
        Section("设置") {
            HStack {
                Text("NMEA 间隔")
                Slider(value: $store.nmeaIntervalMs, in: 200...5000, step: 100)
                Text("\(Int(store.nmeaIntervalMs))ms").monospacedDigit()
            }
            Toggle("微抖动（模拟 GPS 噪声）", isOn: $store.microJitter)
            Toggle("抗回弹（持续补帧）", isOn: $store.antiSnapback)
        }
    }

    private var controlSection: some View {
        Section {
            if store.phase == .idle || store.isFailed {
                Button {
                    store.start()
                } label: {
                    Label("开始注入", systemImage: "location.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    store.stop()
                } label: {
                    Label("停止注入（恢复真实定位）", systemImage: "location.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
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
            Text("机制逆向自 Reloc（dev.reloc.ios）：通过私有框架 CoreAccessories 发布 socketpair 虚拟配件端点，跑完整 iAP2 链路 + MFi 证书认证，把注入坐标当作「硬件 GPS 配件」喂给 locationd，全系统应用可见。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("链路协议常量集中在 IAP2Const；如真机握手/认证在某固件上失败，按日志调整消息/参数 ID 即可。传输、链路、认证三段状态灯可逐步定位。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("注入期间 App 需保持活跃：后台定位 + 静音音频双保活；锁屏长时间注入请留意耗电。停止注入会自动请求一次真实定位刷新系统缓存。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("虚拟定位可能违反部分应用的服务条款（打卡/游戏类），请自行评估风险；本项目 GPL-3.0 发布。")
                .font(.footnote).foregroundStyle(.orange)
        }
    }

    private var isBusy: Bool {
        store.phase == .linking || store.phase == .ready || store.phase == .injecting
    }

    private var phaseText: String {
        switch store.phase {
        case .idle: return "未注入"
        case .linking: return "链路建立中"
        case .ready: return "定位流就绪"
        case .injecting: return "注入中"
        case .failed(let e): return "失败：\(e)"
        }
    }

    private var phaseOK: Bool {
        switch store.phase {
        case .injecting, .ready: return true
        default: return false
        }
    }

    private static func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    private func row(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(ok ? Color.secondary : Color.orange).font(.footnote)
        }
    }
}
