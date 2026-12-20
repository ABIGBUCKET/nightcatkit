// SPDX-License-Identifier: GPL-3.0-only
//
//  OverlayKeys.swift
//  Carrier Bundle Overlay 键位定义（特征开关与国内 PLMN 表）。
//
//  键位语义依据 AlecDusheck/carrier-explode 的 iOS carrier.plist 字段档案
//  与 leixueyang/FiveA 的实机教程（均为公开资料）：
//  - IntlDataRoamingAllowed: "Networks where international data roaming is
//    allowed without the roaming switch" —— 无需打开数据漫游开关即可漫游上网
//  - Show5GStandaloneSwitch / Supports5GStandalone / Enable5GStandaloneByDefault
//  - ShowVoNRSwitch / SupportsVoNR / EnableVoNRByDefault
//  - DataIndicatorOverrideForNRMmwave = NRPlus → 状态栏 5G+（5G-A 路线）
//

import Foundation

enum OverlayKeys {
    // 免漫游
    static let intlDataRoamingAllowed = "IntlDataRoamingAllowed"

    // 独立 5G（SA）
    static let show5GStandaloneSwitch = "Show5GStandaloneSwitch"
    static let supports5GStandalone = "Supports5GStandalone"
    static let enable5GStandaloneByDefault = "Enable5GStandaloneByDefault"

    // 5G 高清通话（VoNR）
    static let showVoNRSwitch = "ShowVoNRSwitch"
    static let supportsVoNR = "SupportsVoNR"
    static let enableVoNRByDefault = "EnableVoNRByDefault"

    // 状态栏 5G+/5G-A 显示
    static let dataIndicatorOverrideForNRMmwave = "DataIndicatorOverrideForNRMmwave"
    static let nrPlusValue = "NRPlus"

    /// 国内 MCC=460 全量常用 PLMN（移动/联通/电信/广电及预留段）。
    /// 写入 IntlDataRoamingAllowed，让 QPE eSIM 漫游到任一国内网络都免开关。
    static let domesticPLMNs: [String] = [
        "46000", "46001", "46002", "46003", "46004", "46005", "46006", "46007",
        "46008", "46009", "46011", "46012", "46013", "46015", "46016", "46017",
        "46018", "46019", "46020", "46021", "46022", "46023", "46024", "46025",
        "46026", "46027", "46028", "46029", "46030", "46031",
    ]

    /// 常用预设（UI 下拉）
    static let commonPLMNs: [(plmn: String, label: String)] = [
        ("46000", "中国移动 46000"),
        ("46001", "中国联通 46001"),
        ("46003", "中国电信 46003"),
        ("46005", "中国电信 46005"),
        ("46006", "中国联通 46006"),
        ("46007", "中国移动 46007"),
        ("46011", "中国电信 46011"),
        ("46015", "中国广电 46015"),
        ("46020", "中国广电 46020"),
    ]
}

/// 一份 overlay 文件上当前生效的特征状态。
struct OverlayFeatureState: Equatable {
    var freeRoaming = false
    var standalone5G = false
    var voNR = false
    var show5GA = false
}

/// 应用的目标选项（三个主开关 + 进阶显示开关）。
struct CarrierOptions: Equatable {
    var freeRoaming = false
    var standalone5G = false
    var voNR = false
    var show5GA = false
}
