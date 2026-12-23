// SPDX-License-Identifier: GPL-3.0-only
//
//  BeautifyView.swift
//  状态栏美化编辑器：运营商名/信号条数/时间/电池/Wi-Fi/面包屑 + 隐藏图标。
//  机制与 Facet（GPL-3.0）同源：写 StatusBarOverrides.archive，注销生效。

import SwiftUI

struct BeautifyView: View {
    @ObservedObject private var store = SecondStore.shared
    @State private var config: StatusBarConfig = loadSaved()
    @State private var busy = false
    @State private var message: String?

    private static let saveKey = "nightcat.statusbar.beautify.v1"

    private static func loadSaved() -> StatusBarConfig {
        guard let data = UserDefaults.standard.data(forKey: "nightcat.statusbar.beautify.v1"),
              let saved = try? JSONDecoder().decode(StatusBarConfig.self, from: data) else {
            return StatusBarConfig()
        }
        return saved
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.saveKey)
        }
    }

    var body: some View {
        Form {
            primarySection
            secondarySection
            miscSection
            hiddenSection
            applySection
            noteSection
        }
        .navigationTitle("状态栏美化")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(store.busy || busy)
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: 主卡

    private var primarySection: some View {
        Section("主卡") {
            Toggle("自定义运营商名", isOn: $config.carrierOn)
            if config.carrierOn {
                TextField("运营商名（≤64 字符）", text: $config.carrier)
            }
            Toggle("自定义信号条数", isOn: $config.gsmOn)
            if config.gsmOn {
                Stepper("信号：\(config.gsmBars) 格", value: $config.gsmBars, in: 0...5)
            }
        }
    }

    // MARK: 副卡

    private var secondarySection: some View {
        Section("副卡") {
            Toggle("隐藏副卡（整条不显示，含名称/信号格）", isOn: $config.hideSecondary)
            if config.hideSecondary {
                TextField("隐藏档案运营商名（必填，如：中国联通）", text: $config.hideSecondaryName)
                Text("隐藏靠写 enabled=false 的副卡条目实现（整条移除）；内部需带一个运营商名给系统认，但界面上不会显示。")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Toggle("自定义副卡运营商名", isOn: $config.secondaryCarrierOn)
                if config.secondaryCarrierOn {
                    TextField("副卡运营商名（≤64 字符）", text: $config.secondaryCarrier)
                }
                Toggle("自定义副卡信号条数", isOn: $config.secondaryGsmOn)
                if config.secondaryGsmOn {
                    Stepper("副卡信号：\(config.secondaryGsmBars) 格", value: $config.secondaryGsmBars, in: 0...5)
                }
            }
        }
    }

    // MARK: 时间 / 电池 / Wi-Fi / 面包屑

    private var miscSection: some View {
        Section("其他") {
            Toggle("自定义时间文本", isOn: $config.timeOn)
            if config.timeOn {
                TextField("时间文本（≤64 字符）", text: $config.time)
            }
            Toggle("自定义电量", isOn: $config.batteryOn)
            if config.batteryOn {
                Stepper("电量：\(config.battery)%", value: $config.battery, in: 0...100)
            }
            Toggle("自定义 Wi-Fi 信号", isOn: $config.wifiOn)
            if config.wifiOn {
                Stepper("Wi-Fi：\(config.wifiBars) 格", value: $config.wifiBars, in: 0...3)
            }
            Toggle("自定义返回导航文本", isOn: $config.breadcrumbOn)
            if config.breadcrumbOn {
                TextField("面包屑文本（≤64 字符）", text: $config.breadcrumb)
            }
        }
    }

    // MARK: 隐藏图标

    private var hiddenSection: some View {
        Section("隐藏图标（enabled=false 整项移除）") {
            Toggle("VPN", isOn: $config.hideVPN)
            Toggle("定位", isOn: $config.hideLocation)
            Toggle("旋转锁", isOn: $config.hideRotationLock)
            Toggle("闹钟", isOn: $config.hideAlarm)
            Toggle("响铃/静音", isOn: $config.hideRingerSilence)
            Toggle("专注模式", isOn: $config.hideQuietMode)
            Toggle("蓝牙", isOn: $config.hideBluetooth)
        }
    }

    // MARK: 应用

    private var applySection: some View {
        Section {
            Button {
                apply()
            } label: {
                if busy {
                    HStack { ProgressView().padding(.trailing, 6); Text("写入中…") }
                } else {
                    Label("写入美化档案", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
            .disabled(busy || store.busy || !config.hasAnyArchiveOverride)
        }
    }

    private var noteSection: some View {
        Section("须知") {
            Text("写入会整份替换 StatusBarOverrides.archive（原档案自动备份，可在主页面「恢复原生」还原）。未开启的条目全部缺席透传实时数据。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("写入后点主页面「注销」生效。注意：恢复/删除档案后必须**重启**而不能注销——注销会让 SpringBoard 把 systemstatusd 缓存的旧覆盖写回磁盘（Facet 实测）。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("时间/运营商等文本最长 64 字符；信号条数主卡 0-5、Wi-Fi 0-3；电量 0-100。档案必须为二进制 plist，XML 会被 SpringBoard 把数字归零。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func apply() {
        save()
        busy = true
        let desired = config
        DispatchQueue.global().async {
            defer { DispatchQueue.main.async { busy = false } }
            do {
                try store.applyBeautify(desired)
                store.refresh()
                DispatchQueue.main.async {
                    message = "美化档案已写入。回主页面点「注销」刷新 SpringBoard 生效。"
                }
            } catch {
                DispatchQueue.main.async {
                    message = "失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
