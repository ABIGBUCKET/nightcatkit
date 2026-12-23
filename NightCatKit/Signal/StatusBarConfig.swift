// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarConfig.swift
//  状态栏美化配置（用户可选项），字段与 Facet 的 StatusBarConfig 对齐，
//  但持久化到 App 沙盒而不是 SpringBoard 目录。

import Foundation

/// 用户面向的美化项。每个 `…On` 开关门控对应的值是否写入档案。
struct StatusBarConfig: Equatable, Codable {
    var carrierOn = false
    var carrier = ""
    var cellularType = 10
    var secondaryCarrierOn = false
    var secondaryCarrier = ""
    var timeOn = false
    var time = ""
    var batteryOn = false
    var battery = 100
    var gsmOn = false
    var gsmBars = 4
    var secondaryGsmOn = false
    var secondaryGsmBars = 4
    var hideSecondary = false
    var hideSecondaryName = ""
    var hidePrimary = false
    var hidePrimaryName = ""
    var wifiOn = false
    var wifiBars = 3
    var breadcrumbOn = false
    var breadcrumb = ""
    var hideVPN = false
    var hideLocation = false
    var hideRotationLock = false
    var hideAlarm = false
    var hideRingerSilence = false
    var hideQuietMode = false
    var hideBluetooth = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        carrierOn = try c.decodeIfPresent(Bool.self, forKey: .carrierOn) ?? false
        carrier = try c.decodeIfPresent(String.self, forKey: .carrier) ?? ""
        cellularType = try c.decodeIfPresent(Int.self, forKey: .cellularType) ?? 10
        secondaryCarrierOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryCarrierOn) ?? false
        secondaryCarrier = try c.decodeIfPresent(String.self, forKey: .secondaryCarrier) ?? ""
        timeOn = try c.decodeIfPresent(Bool.self, forKey: .timeOn) ?? false
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
        batteryOn = try c.decodeIfPresent(Bool.self, forKey: .batteryOn) ?? false
        battery = try c.decodeIfPresent(Int.self, forKey: .battery) ?? 100
        gsmOn = try c.decodeIfPresent(Bool.self, forKey: .gsmOn) ?? false
        gsmBars = try c.decodeIfPresent(Int.self, forKey: .gsmBars) ?? 4
        secondaryGsmOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryGsmOn) ?? false
        secondaryGsmBars = try c.decodeIfPresent(Int.self, forKey: .secondaryGsmBars) ?? 4
        hideSecondary = try c.decodeIfPresent(Bool.self, forKey: .hideSecondary) ?? false
        hideSecondaryName = try c.decodeIfPresent(String.self, forKey: .hideSecondaryName) ?? ""
        hidePrimary = try c.decodeIfPresent(Bool.self, forKey: .hidePrimary) ?? false
        hidePrimaryName = try c.decodeIfPresent(String.self, forKey: .hidePrimaryName) ?? ""
        wifiOn = try c.decodeIfPresent(Bool.self, forKey: .wifiOn) ?? false
        wifiBars = try c.decodeIfPresent(Int.self, forKey: .wifiBars) ?? 3
        breadcrumbOn = try c.decodeIfPresent(Bool.self, forKey: .breadcrumbOn) ?? false
        breadcrumb = try c.decodeIfPresent(String.self, forKey: .breadcrumb) ?? ""
        hideVPN = try c.decodeIfPresent(Bool.self, forKey: .hideVPN) ?? false
        hideLocation = try c.decodeIfPresent(Bool.self, forKey: .hideLocation) ?? false
        hideRotationLock = try c.decodeIfPresent(Bool.self, forKey: .hideRotationLock) ?? false
        hideAlarm = try c.decodeIfPresent(Bool.self, forKey: .hideAlarm) ?? false
        hideRingerSilence = try c.decodeIfPresent(Bool.self, forKey: .hideRingerSilence) ?? false
        hideQuietMode = try c.decodeIfPresent(Bool.self, forKey: .hideQuietMode) ?? false
        hideBluetooth = try c.decodeIfPresent(Bool.self, forKey: .hideBluetooth) ?? false
    }

    var isEmpty: Bool { self == StatusBarConfig() }

    var hasAnyArchiveOverride: Bool {
        (carrierOn && !carrier.isEmpty)
            || (secondaryCarrierOn && !secondaryCarrier.isEmpty)
            || (timeOn && !time.isEmpty)
            || batteryOn
            || gsmOn
            || secondaryGsmOn
            || wifiOn
            || (breadcrumbOn && !breadcrumb.isEmpty)
            || hideVPN || hideLocation || hideRotationLock || hideAlarm
            || hideRingerSilence || hideQuietMode || hideBluetooth
            || hideSecondary || hidePrimary
    }
}
