// SPDX-License-Identifier: GPL-3.0-only
//
//  BeautifyView.swift
//  状态栏美化编辑器：运营商名/信号条数/时间/电池/Wi-Fi/面包屑 + 隐藏图标。
//  机制与 Facet（GPL-3.0）同源：写 StatusBarOverrides.archive，注销生效。

import SwiftUI
import CoreTelephony

struct BeautifyView: View {
    @ObservedObject private var store = SecondStore.shared
    @State private var config: StatusBarConfig = loadSaved()
    @State private var busy = false
    @State private var message: String?
    @State private var canRespring = false
    @State private var showRespring = false
    @State private var detectedPrimary = ""
    @State private var detectedSecondary = ""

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
        .onAppear {
            detectCarrierNames()
            if config.hideSecondary, config.hideSecondaryName.isEmpty, !detectedSecondary.isEmpty {
                config.hideSecondaryName = detectedSecondary
            }
            if config.hidePrimary, config.hidePrimaryName.isEmpty, !detectedPrimary.isEmpty {
                config.hidePrimaryName = detectedPrimary
            }
        }
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } })) {
            if canRespring {
                Button("立即刷新 SpringBoard") { showRespring = true }
                Button("稍后", role: .cancel) {}
            } else {
                Button("好", role: .cancel) {}
            }
        } message: {
            Text(message ?? "")
        }
        .sheet(isPresented: $showRespring) { NeoSpringView() }
    }

    // MARK: 主卡

    private var primarySection: some View {
        Section("主卡") {
            Toggle("隐藏主卡信号（整条不显示，不影响通话）", isOn: $config.hidePrimary)
            if config.hidePrimary {
                hideNameField(placeholder: "主卡运营商名（可留空，自动取当前主卡名）",
                              text: $config.hidePrimaryName, detected: detectedPrimary)
            } else {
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
    }

    // MARK: 副卡

    private var secondarySection: some View {
        Section {
            Toggle("隐藏副卡（整条不显示，含名称/信号格）", isOn: $config.hideSecondary)
            if config.hideSecondary {
                hideNameField(placeholder: "副卡运营商名（可留空，自动取当前副卡名）",
                              text: $config.hideSecondaryName, detected: detectedSecondary)
                Text("隐藏只隐藏显示，不关卡、不影响信号与通话；写入后档案自动锁只读 0444，点「注销 / 刷新 SpringBoard」即可生效（不用重启）。")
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
        } header: {
            Text("副卡")
        } footer: {
            Text("隐藏与美化写在同一份档案里，一次写入同时生效；隐藏档名称留空时自动填入检测到的当前卡名。")
        }
    }

    private func hideNameField(placeholder: String, text: Binding<String>, detected: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: text)
                .autocorrectionDisabled()
            if !detected.isEmpty {
                Button("填入当前卡名：\(detected)") {
                    text.wrappedValue = detected
                }
                .font(.footnote)
                .buttonStyle(.borderless)
            }
        }
    }

    private func detectCarrierNames() {
        DispatchQueue.global().async {
            var names: [String] = []
            let info = CTTelephonyNetworkInfo()
            if let providers = info.serviceSubscriberCellularProviders {
                for key in providers.keys.sorted() {
                    if let n = providers[key]?.carrierName, !n.isEmpty, !names.contains(n) { names.append(n) }
                }
            }
            DispatchQueue.main.async {
                if names.count >= 2 {
                    detectedPrimary = names[0]
                    detectedSecondary = names[1]
                } else if names.count == 1 {
                    if detectedPrimary.isEmpty { detectedPrimary = names[0] }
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
            .tint(NCTheme.accent)
            .disabled(busy || store.busy || !config.hasAnyArchiveOverride)
        }
    }

    private var noteSection: some View {
        NCNoticeSection(title: "须知", items: [
            "隐藏主卡/副卡与美化合并为同一份档案：隐藏 = 对应蜂窝条目写 enabled=false（类名与槽位一致），只隐藏显示，不影响信号与通话。",
            "写入会整份替换 StatusBarOverrides.archive（原档案自动备份，可在主页面「恢复原生」还原）。未开启的条目全部缺席透传实时数据。",
            "写入后自动把档案锁只读 0444（防 systemstatusd / 系统缓存把旧覆盖写回），点「注销」刷新 SpringBoard 即生效，含隐藏主卡/副卡也不用重启；若刷新没完成再重启手机。恢复/删除档案后必须重启手机，不能只注销。",
            "时间/运营商等文本最长 64 字符；信号条数主卡 0-5、Wi-Fi 0-3；电量 0-100。档案必须为二进制 plist，XML 会被 SpringBoard 把数字归零。"
        ])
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
                    canRespring = true
                    message = "档案已写入并校验，已锁只读 0444。\n\n点「立即刷新 SpringBoard」即可生效（不用重启）；若刷新没完成，再手动重启手机。"
                }
            } catch {
                DispatchQueue.main.async {
                    canRespring = false
                    message = "失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
