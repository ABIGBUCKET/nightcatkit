// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarArchive.swift
//  iOS 27+ ``StatusBarOverrides.archive`` writer — 完整美化版。
//
//  Derived from huami1314/Facet (GPL-3.0), Sources/Core/StatusBarArchive.swift。
//  iOS 27 起 SpringBoard 经 SBSystemStatusStatusBarOverridesArchiver 读取
//  /var/mobile/Library/SpringBoard/StatusBarOverrides.archive（NSKeyedArchiver
//  二进制 plist），root 为 _SBSystemStatusStatusBarOverridesArchiveRecord，
//  statusBarData 是完整 STStatusBarData（蜂窝/时钟/电池/Wi-Fi/返回导航）。
//
//  档案必须是**二进制** plist：同样的图写 XML 时字符串正常但数字字段会被
//  SpringBoard 归一化成 0（Facet 踩过的坑）。
//
//  缺席的条目全部实时透传（主卡/Wi-Fi/电量不动）——GoldenNugget 9.5.1+ 与
//  Prognosticate-X 硬件研究验证过。
//
//  本文件的 hideSecondaryData() 保留自 HideSecond 时代：NOSTATUS 形态
//  （secondaryCellularEntry = { enabled: true }，其余全缺省 → 整条副卡不渲染）。

import Foundation

enum StatusBarArchive {
    static let dir = "/private/var/mobile/Library/SpringBoard"
    static let path = dir + "/StatusBarOverrides.archive"
    /// iOS 26 及以下的旧版覆盖文件；27+ 正常不存在，但其他工具可能遗留，恢复原生时一并清掉。
    static let legacyPath = dir + "/statusBarOverrides"
    static let backupDir = dir + "/.hidesecond"
    static let backupPath = backupDir + "/StatusBarOverrides.archive.orig"
    static let statePath = backupDir + "/state.json"

    private static let cellularChain = [
        "STStatusBarDataCellularEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let wifiChain = [
        "STStatusBarDataWifiEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let batteryChain = [
        "STStatusBarDataBatteryEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let stringChain = [
        "STStatusBarDataStringEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let entryChain = [
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let boolEntryChain = [
        "STStatusBarDataBoolEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let locationChain = [
        "STStatusBarDataLocationEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let quietModeChain = [
        "STStatusBarDataQuietModeEntry",
        "STStatusBarDataBoolImageEntry",
        "STStatusBarDataImageEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let bluetoothChain = [
        "STStatusBarDataBluetoothEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static func classDef(_ name: String, _ chain: [String]) -> BPValue {
        .dict([
            ("$classname", .string(name)),
            ("$classes", .array(chain.map { .string($0) })),
        ])
    }

    /// Builds the full beautify archive (binary plist) from a `StatusBarConfig`.
    static func data(from config: StatusBarConfig) -> Data? {
        var objects: [BPValue] = [.string("$null")]
        func add(_ value: BPValue) -> Int {
            objects.append(value)
            return objects.count - 1
        }

        var dataPairs: [(String, BPValue)] = []
        var rootPairs: [(String, BPValue)] = []
        let rootIndex = add(.dict([]))
        let dataIndex = add(.dict([]))
        rootPairs.append(("statusBarData", .uid(dataIndex)))

        var classCache: [String: Int] = [:]
        func classUID(_ name: String, _ chain: [String]) -> BPValue {
            if let existing = classCache[name] { return .uid(existing) }
            let idx = add(classDef(name, chain))
            classCache[name] = idx
            return .uid(idx)
        }

        func addCellular(_ carrier: String?, bars: Int?, type: Int = 0) -> Int {
            let clamped = max(0, min(5, bars ?? 4))
            let clampedType = max(0, min(15, type))
            let textRef: BPValue
            if let carrier, !carrier.isEmpty {
                textRef = .uid(add(.string(String(carrier.prefix(64)))))
            } else {
                textRef = .uid(0)
            }
            let pairs: [(String, BPValue)] = [
                ("badgeString", .uid(0)),
                ("callForwardingEnabled", .bool(false)),
                ("crossfadeString", textRef),
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clamped)),
                ("enabled", .bool(true)),
                ("isBootstrapCellular", .bool(false)),
                ("lowDataModeActive", .bool(false)),
                ("numberSharingState", .int(0)),
                ("rawValue", .int(clamped)),
                ("showsSOSWhenDisabled", .bool(false)),
                ("sosAvailable", .bool(false)),
                ("status", .int(5)),
                ("string", textRef),
                ("suffixString", .uid(0)),
                ("type", .int(clampedType)),
                ("wifiCallingEnabled", .bool(false)),
                ("$class", classUID("STStatusBarDataCellularEntry", cellularChain)),
            ]
            return add(.dict(pairs))
        }

        func addHiddenSecondary(name: String?) -> Int {
            var pairs: [(String, BPValue)] = [("enabled", .bool(false))]
            if let name, !name.isEmpty {
                let idx = add(.string(String(name.prefix(64))))
                pairs.append(("crossfadeString", .uid(idx)))
                pairs.append(("string", .uid(idx)))
            }
            pairs.append(("$class", classUID("STStatusBarDataEntry", entryChain)))
            return add(.dict(pairs))
        }

        func addStringEntry(_ text: String) -> Int {
            let textIndex = add(.string(String(text.prefix(64))))
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(true)),
                ("stringValue", .uid(textIndex)),
                ("$class", classUID("STStatusBarDataStringEntry", stringChain)),
            ]
            return add(.dict(pairs))
        }

        func addBattery(_ percent: Int) -> Int {
            let clamped = max(0, min(100, percent))
            let pairs: [(String, BPValue)] = [
                ("capacity", .int(clamped)),
                ("detailString", .uid(0)),
                ("enabled", .bool(true)),
                ("prominentlyShowsDetailString", .int(0)),
                ("saverModeActive", .int(0)),
                ("state", .int(0)),
                ("$class", classUID("STStatusBarDataBatteryEntry", batteryChain)),
            ]
            return add(.dict(pairs))
        }

        func addWifi(_ bars: Int) -> Int {
            let clamped = max(0, min(3, bars))
            let pairs: [(String, BPValue)] = [
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clamped)),
                ("enabled", .bool(true)),
                ("lowDataModeActive", .bool(false)),
                ("rawValue", .int(clamped)),
                ("status", .int(5)),
                ("string", .uid(0)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataWifiEntry", wifiChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataEntry", entryChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledBoolEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataBoolEntry", boolEntryChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledLocationEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(false)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataLocationEntry", locationChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledQuietModeEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("focusName", .uid(0)),
                ("imageName", .uid(0)),
                ("$class", classUID("STStatusBarDataQuietModeEntry", quietModeChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledBluetoothEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("batteryEntry", .uid(0)),
                ("enabled", .bool(false)),
                ("state", .int(0)),
                ("$class", classUID("STStatusBarDataBluetoothEntry", bluetoothChain)),
            ]
            return add(.dict(pairs))
        }

        let hasPrimaryCellular = (config.carrierOn && !config.carrier.isEmpty) || config.gsmOn
        if hasPrimaryCellular {
            let name = config.carrierOn ? config.carrier : nil
            let bars = config.gsmOn ? config.gsmBars : nil
            dataPairs.append(("cellularEntry", .uid(addCellular(name, bars: bars, type: config.cellularType))))
        }
        if config.hideSecondary {
            dataPairs.append(("secondaryCellularEntry", .uid(addHiddenSecondary(name: config.hideSecondaryName))))
        } else if (config.secondaryCarrierOn && !config.secondaryCarrier.isEmpty) || config.secondaryGsmOn {
            let name = config.secondaryCarrierOn ? config.secondaryCarrier : nil
            let bars = config.secondaryGsmOn ? config.secondaryGsmBars : nil
            let secondaryType = hasPrimaryCellular ? 0 : config.cellularType
            dataPairs.append(("secondaryCellularEntry", .uid(addCellular(name, bars: bars, type: secondaryType))))
        }
        if config.timeOn && !config.time.isEmpty {
            let entryIdx = addStringEntry(config.time)
            dataPairs.append(("timeEntry", .uid(entryIdx)))
            dataPairs.append(("shortTimeEntry", .uid(entryIdx)))
        }
        if config.batteryOn {
            dataPairs.append(("mainBatteryEntry", .uid(addBattery(config.battery))))
        }
        if config.wifiOn {
            dataPairs.append(("wifiEntry", .uid(addWifi(config.wifiBars))))
        }
        if config.breadcrumbOn && !config.breadcrumb.isEmpty {
            dataPairs.append(("backNavigationEntry", .uid(addStringEntry(config.breadcrumb))))
        }
        if config.hideVPN {
            dataPairs.append(("vpnEntry", .uid(addDisabledEntry())))
        }
        if config.hideLocation {
            dataPairs.append(("locationEntry", .uid(addDisabledLocationEntry())))
        }
        if config.hideRotationLock {
            dataPairs.append(("rotationLockEntry", .uid(addDisabledEntry())))
        }
        if config.hideAlarm {
            dataPairs.append(("alarmEntry", .uid(addDisabledEntry())))
        }
        if config.hideRingerSilence {
            dataPairs.append(("ringerSilenceEntry", .uid(addDisabledBoolEntry())))
        }
        if config.hideQuietMode {
            dataPairs.append(("quietModeEntry", .uid(addDisabledQuietModeEntry())))
        }
        if config.hideBluetooth {
            dataPairs.append(("bluetoothEntry", .uid(addDisabledBluetoothEntry())))
        }

        dataPairs.append(("$class", classUID("STStatusBarData", ["STStatusBarData", "NSObject"])))
        objects[dataIndex] = .dict(dataPairs)

        let setClass = classUID("NSSet", ["NSSet", "NSObject"])
        rootPairs.append(("suppressedBackgroundActivityIdentifiers",
                          .uid(add(.dict([
                            ("$class", setClass),
                            ("NS.objects", .array([])),
                          ])))))
        rootPairs.append(("$class", classUID(
            "_SBSystemStatusStatusBarOverridesArchiveRecord",
            ["_SBSystemStatusStatusBarOverridesArchiveRecord", "NSObject"])))
        objects[rootIndex] = .dict(rootPairs)

        let archive = BPValue.dict([
            ("$archiver", .string("NSKeyedArchiver")),
            ("$version", .int(100000)),
            ("$top", .dict([("root", .uid(rootIndex))])),
            ("$objects", .array(objects)),
        ])
        let encoded = BinaryPlist.encode(archive)
        return encoded.isEmpty ? nil : encoded
    }

    /// 旧版单功能：隐藏副卡（整份替换，其余条目透传实时数据）。
    /// - name 非空时写入 string 字段。IPCCWatch 实测路径表明：隐藏条目
    ///   必须带运营商名（"名称为空时自动用当前副卡名"），纯 NOSTATUS
    ///   （无名称）在部分机型上被 SpringBoard 视为无效覆盖 → 回退实时。
    /// - disabled=true 走 enabled=false 的"条目禁用"形态（与美化 hideVPN
    ///   同款，iOS 27 验证过能让图标消失）。
    static func hideSecondaryData(disabled: Bool = false, name: String? = nil) -> Data {
        var objects: [BPValue] = [.string("$null")]
        func add(_ value: BPValue) -> Int {
            objects.append(value)
            return objects.count - 1
        }

        var classCache: [String: Int] = [:]
        func classUID(_ name: String, _ chain: [String]) -> BPValue {
            if let existing = classCache[name] { return .uid(existing) }
            let idx = add(classDef(name, chain))
            classCache[name] = idx
            return .uid(idx)
        }

        let rootIndex = add(.dict([]))
        let dataIndex = add(.dict([]))

        // The hide entry: enabled flag + optional carrier name, everything
        // else omitted. Decoding an omitted key yields nil string / 0
        // displayValue / 0 status, which SpringBoard renders as "no secondary
        // cellular item at all".
        var hidePairs: [(String, BPValue)] = [
            ("enabled", .bool(!disabled)),
        ]
        if let name, !name.isEmpty {
            let idx = add(.string(String(name.prefix(64))))
            // 与 addCellular() 对齐：名称同时写 crossfadeString 与 string。
            // 部分机型只认 crossfadeString 作展示名，只写 string 会导致
            // 「名称改了不生效」。
            hidePairs.append(("crossfadeString", .uid(idx)))
            hidePairs.append(("string", .uid(idx)))
        }
        hidePairs.append(("$class", disabled
            ? classUID("STStatusBarDataEntry", entryChain)
            : classUID("STStatusBarDataCellularEntry", cellularChain)))
        let hideEntry = add(.dict(hidePairs))

        objects[dataIndex] = .dict([
            ("secondaryCellularEntry", .uid(hideEntry)),
            ("$class", classUID("STStatusBarData", ["STStatusBarData", "NSObject"])),
        ])

        var rootPairs: [(String, BPValue)] = [
            ("statusBarData", .uid(dataIndex)),
        ]
        rootPairs.append(("suppressedBackgroundActivityIdentifiers",
                          .uid(add(.dict([
                            ("$class", classUID("NSSet", ["NSSet", "NSObject"])),
                            ("NS.objects", .array([])),
                          ])))))
        rootPairs.append(("$class", classUID(
            "_SBSystemStatusStatusBarOverridesArchiveRecord",
            ["_SBSystemStatusStatusBarOverridesArchiveRecord", "NSObject"])))
        objects[rootIndex] = .dict(rootPairs)

        let archive = BPValue.dict([
            ("$archiver", .string("NSKeyedArchiver")),
            ("$version", .int(100000)),
            ("$top", .dict([("root", .uid(rootIndex))])),
            ("$objects", .array(objects)),
        ])
        return BinaryPlist.encode(archive)
    }

    // MARK: - Read-back diagnostics

    struct SecondaryState: Equatable {
        var entryPresent = false
        var enabled = false
        var name: String?
        /// True when the archive is our hide profile (byte-identical, or the
        /// NOSTATUS shape recognized semantically after a system rewrite).
        var isOurHideProfile = false
        var note: String?
    }

    /// Decodes an existing archive far enough to report the secondary entry.
    /// Returns nil when the data is not a valid archive at all.
    static func secondaryState(from data: Data) -> SecondaryState? {
        guard let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(Record.self, forClassName: "_SBSystemStatusStatusBarOverridesArchiveRecord")
        decoder.setClass(BarData.self, forClassName: "STStatusBarData")
        decoder.setClass(Cellular.self, forClassName: "STStatusBarDataCellularEntry")
        let record = decoder.decodeObject(of: Record.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard decoder.error == nil, let bar = record?.bar else {
            return nil
        }
        var state = SecondaryState()
        if let secondary = bar.secondary {
            state.entryPresent = true
            state.enabled = secondary.enabled
            state.name = secondary.name
        }
        // Byte-identical to the current hide profile, OR semantically ours:
        // a secondary entry that is enabled with no carrier name is exactly
        // what our NOSTATUS hide profile decodes to. SpringBoard may rewrite
        // the archive after respring (normalizing object layout), and hide
        // profiles written by earlier versions differ byte-wise — the byte
        // compare alone would then falsely report "覆盖来自其他工具".
        let byteIdentical = (data == hideSecondaryData())
        let nostatus = state.entryPresent && state.enabled && state.name == nil
        let disabledShape = state.entryPresent && !state.enabled
        state.isOurHideProfile = byteIdentical || nostatus || disabledShape
        if !byteIdentical && state.isOurHideProfile {
            state.note = disabledShape
                ? "禁用形态 enabled=false，语义判定；档案可能已被系统重排"
                : "隐藏形态（语义判定，档案可能已被系统重排）"
        }
        return state
    }

    @objc(HideSecondStatusBarRecord)
    private final class Record: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let bar: BarData?
        required init?(coder: NSCoder) {
            bar = coder.decodeObject(of: BarData.self, forKey: "statusBarData")
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(HideSecondStatusBarData)
    private final class BarData: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let secondary: Cellular?
        required init?(coder: NSCoder) {
            secondary = coder.decodeObject(of: Cellular.self, forKey: "secondaryCellularEntry")
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(HideSecondStatusBarCellular)
    private final class Cellular: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let enabled: Bool
        let name: String?
        required init?(coder: NSCoder) {
            enabled = coder.decodeBool(forKey: "enabled")
            name = coder.decodeObject(of: NSString.self, forKey: "string") as String?
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }
}
