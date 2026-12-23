// SPDX-License-Identifier: GPL-3.0-only
//
//  AdRules.swift
//  开屏广告缓存特征匹配（三层模型，照搬自 Erosion 体系并在其上加强）：
//
//  规则概念（广告 SDK 目录名、按 App 精确路径、哨兵 + 0555/0444 锁死、
//  白名单/自定义路径模型）来自 Erosion-CN（GPL-3.0，github.com/Kianuni/Erosion-CN），
//  参考实现 muzifafa/adlock-hotd0g（GPL-3.0-or-later）。目录/文件名是第三方
//  广告 SDK 的事实标识符。
//
//  三层匹配（加强点：我们叠加 hotd0g 全容器枚举 + 父目录一次授权 + 自定义路径）：
//  1. 泛匹配 —— Documents / Library/Caches / Library/Application Support / tmp
//     下浅扫，目录名/文件名按 SDK 名表与 token 启发式分类
//  2. per-app —— bundleID 精确路径表
//  3. 兜底 —— 旧版精确相对路径表（AdRules.all）
//
//  两类锁死目标：
//  - .directory：广告 SDK 开屏图缓存目录 → 清空内容 + chmod 0555 + 哨兵
//  - .config：开屏广告索引/配置文件（JSON/Plist）→ 截断 0 字节 + chmod 0444
//
//  限制（与 Erosion 一致）：只能拦截「写入本地缓存」的开屏广告；
//  服务端实时下发或内存直载的开屏需配合代理工具去广告规则。

import Foundation
import Darwin

struct AdRule: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case directory
        case jsonConfig
        case plistConfig
    }

    let id: String
    /// 展示名（App / SDK）
    let label: String
    /// 相对数据容器（或 AppGroup 容器）根的路径
    let relativePath: String
    let kind: Kind
    /// 已知锁死该目录会触发目标 App 启动闪退 → 默认只清空不锁（可在页内改）
    let risky: Bool

    var isConfig: Bool { kind != .directory }
}

enum AdRules {
    /// 防重建哨兵文件名（Erosion 用 .erosion_adlock，我们用自己的，互不冲突）
    static let sentinelName = ".nightcat_adlock"

    static let appContainersRoot = "/private/var/mobile/Containers/Data/Application"
    static let appGroupContainersRoot = "/private/var/mobile/Containers/Shared/AppGroup"

    /// 泛匹配浅扫的标准子目录
    static let shallowScanRoots = ["Documents", "Library/Caches", "Library/Application Support", "tmp"]
    /// 泛匹配最大下探深度（根的直接子项是 depth 1）。v1.9.15 起真正递归下钻
    /// （有界：深度 ≤ 3 + 每层条目上限 + 每容器总预算），能看到深层广告缓存。
    static let shallowScanMaxDepth = 3
    static let appGroupScanMaxDepth = 3
    /// 每个容器允许遍历的条目总数（预算），防止巨目录拖死扫描
    static let appScanBudget = 3000
    static let appGroupScanBudget = 2000

    // MARK: - 保护名单（照搬 Erosion 并加强）

    /// 这些容器永不扫描/触碰
    static let protectedIdentifiers: Set<String> = [
        "com.apple.posterboard", "com.apple.springboard", "com.apple.preferences",
        "com.apple.mobilephone", "com.jbdotparty.erosion",
    ]

    /// AppGroup 前缀永不扫描（系统组 + 代理/VPN 工具共享容器）
    static let ignoredAppGroupPrefixes: [String] = [
        "group.com.apple.", "systemgroup.", "group.com.jbdotparty.",
        "group.com.muzifafa.adlock", "group.com.nssurge.", "group.com.liguangming.",
        "group.com.luo.", "group.com.loon", "group.ws.stash.",
    ]

    /// 永不匹配、永不下钻的目录名（快照/WebKit/cookie/下载/数据库等）
    static let neverTouchNames: Set<String> = [
        "splashboard", "webkit", "fscacheddata", "com.apple.nsurlsessiond",
        "cookies", "httpstorages", "preferences", "saved application state",
        "cloudkit", "snapshots", "flutter_assets", "downloads", "download",
        "uploads", "upload", "preload", "shaders", "shadercache",
        "metadata", "payload", "avatars", "database", "databases",
        "systemdata", "system", "bundle",
    ]

    // MARK: - 泛匹配：广告 SDK 目录名（照搬 Erosion 全表）

    /// lowercased 目录名 → 展示名
    static let adDirectoryNames: [String: String] = [
        // 快手 / Kwai
        "ksadsdk": "快手广告 SDK (KSAdSDK)",
        "ksadcache": "快手广告缓存",
        "ksad_cache": "快手广告缓存",
        "com.kwad.sdk": "快手联盟 (Kwad)",
        "kwadsdk": "快手联盟 SDK",
        // 穿山甲 / Pangle / 字节
        "buadsdk": "穿山甲广告 (BUAdSDK)",
        "csjadsdk": "穿山甲广告 SDK",
        "csjadcache": "穿山甲广告缓存",
        "pangle_sdk": "穿山甲 Pangle SDK",
        "panglesdk": "穿山甲 Pangle SDK",
        "bytedancead": "字节广告缓存",
        "ttadsdk": "字节穿山甲 (TTAdSDK)",
        "pangolinad": "穿山甲广告 (Pangolin)",
        "gromoread": "GroMore 聚合广告",
        "ttadsplashsimplecache": "穿山甲开屏广告缓存 (TTAdSplashSimpleCache)",
        // 腾讯优量汇 / TAD
        "gdtmobsdk": "腾讯优量汇 (GDTMobSDK)",
        "gdt_splash": "优量汇开屏缓存",
        "gdtsplash": "优量汇开屏缓存",
        "gdtadcache": "优量汇广告缓存",
        "gdtnetcache": "优量汇网络缓存",
        "tadcache": "腾讯广告缓存 (TADCache)",
        "tencentad": "腾讯广告缓存",
        "qq_ad_cache": "腾讯广告缓存",
        "ylhadsdk": "优量汇广告 SDK",
        // 百度百青藤
        "baidumobad": "百度百青藤广告 (BaiduMobAd)",
        "bd_ad_cache": "百度广告缓存",
        "baidusplashad": "百度开屏广告",
        "bdsplashad": "百度开屏广告缓存 (BDSplashAd)",
        // 其他国内 SDK
        "beizisdk": "倍孜开屏广告 (BeiZi)",
        "beiziad": "倍孜广告缓存 (BeiZi)",
        "octopusad": "章鱼广告 (OctopusAd)",
        "jadyun": "京东直投广告 (JADYun)",
        "jdadsdk": "京东广告 SDK",
        "startadimage": "开屏广告图片缓存 (startADImage)",
        "sigmob": "Sigmob 广告 SDK",
        "windadsdk": "Sigmob / WindAd",
        "windad": "WindAd 广告缓存",
        "anythinksdk": "TopOn 聚合广告 (AnyThink)",
        "toponsdk": "TopOn 聚合广告 SDK",
        "tradplus": "TradPlus 聚合广告",
        "mintegral": "Mintegral 广告 SDK",
        "mtgadcache": "Mintegral 广告缓存",
        "tanxad": "阿里妈妈 Tanx 广告",
        "tanxsdk": "阿里妈妈 Tanx SDK",
        "sakuraad": "樱花广告 SDK",
        "ubixad": "优比客思广告 (UbixAd)",
        "qumengad": "趣盟广告 (QuMeng)",
        // 海外 SDK
        "googlemobileads": "Google Mobile Ads",
        "gadcache": "Google AdMob 缓存",
        "unityads": "Unity Ads 缓存",
        "unityadscache": "Unity Ads 缓存",
        "vunglecache": "Vungle 广告缓存",
        "vungle_cache": "Vungle 广告缓存",
        "applovin": "AppLovin 广告缓存",
        "chartboost": "Chartboost 广告缓存",
        "inmobicache": "InMobi 广告缓存",
        "ironsource": "ironSource 广告缓存",
        // 通用开屏/启动广告目录名
        "splashad": "开屏广告缓存",
        "splashads": "开屏广告缓存",
        "splashadcache": "开屏广告缓存",
        "splash_ad": "开屏广告缓存",
        "splash_ads": "开屏广告缓存",
        "splashscreenad": "开屏广告缓存",
        "launchad": "启动开屏广告",
        "launchads": "启动开屏广告",
        "launchadcache": "启动广告缓存",
        "launch_ad": "启动广告缓存",
        "xhlaunchadcache": "XHLaunchAd 开屏广告",
        "xhlaunchad": "XHLaunchAd 开屏广告",
        "jwlaunchad": "JWLaunchAd 开屏广告",
        "openscreenad": "开屏广告目录",
        "open_screen_ad": "开屏广告目录",
        "adsplash": "开屏广告目录",
        "adcache": "应用内广告缓存",
        "adscache": "应用内广告缓存",
        "ad_cache": "应用内广告缓存",
        "ads_cache": "应用内广告缓存",
        "advertisingcache": "广告缓存目录",
        "startupad": "启动广告缓存",
        "startupads": "启动广告缓存",
        "bootad": "开机广告缓存",
        // 应用自有广告缓存目录名
        "wb_ad_cache": "微博开屏广告缓存",
        "wbadcache": "微博广告缓存",
        "zhadcache": "知乎广告缓存",
        "xyadcache": "小红书广告缓存",
        "qmadcache": "QQ音乐广告缓存",
        "xmlyadcache": "喜马拉雅广告缓存",
        "com.pinterest.pindiskcache.cnlaunchsplashfilediskcache": "菜鸟开屏广告缓存 (CNLaunchSplash)",
        // 优量汇 GDT 全家桶（国内最常见的开屏广告 SDK）
        "gdt": "腾讯优量汇广告 (GDT)",
        "gdtcrash": "优量汇广告缓存 (GDTCrash)",
        "gdtmec": "优量汇广告缓存 (GDTMEC)",
        "gdtmecscript": "优量汇广告脚本缓存 (GDTMECSCRIPT)",
        "gdtmedia": "优量汇广告素材 (GDTMedia)",
        "tggdt": "优量汇广告 (TGGDT)",
        "tencent_gdtimg": "优量汇广告图片缓存",
        "tencent_gdtres": "优量汇广告资源缓存",
        // 穿山甲 CSJ / Pangle 补充
        "csjdatarulefiles": "穿山甲广告规则文件 (CSJDataRuleFiles)",
        "csjlottieresources": "穿山甲广告 Lottie 资源",
        "bu_splash_cache": "穿山甲开屏缓存",
        "bu_nosplash_cache": "穿山甲非开屏缓存",
        "cn_buadsdk_file_cache": "穿山甲文件缓存",
        // 快手补充
        "ksadcrash": "快手广告缓存 (KSAdCrash)",
        "ksad_cookie": "快手广告 Cookie",
        // TopOn / 聚合
        "atadcache": "TopOn 广告缓存 (ATADCache)",
        "anythinksdkagentevent": "TopOn 聚合广告事件",
        "mcadcache": "聚合广告缓存 (MCADCache)",
        // 京东直投 / TME / 其他 SDK
        "jadcachename": "京东直投广告缓存 (JAD)",
        "jadsdkpreloadcache": "京东直投预加载缓存",
        "tmeadcachefinder": "TME 广告缓存",
        "msadsdk": "广告 SDK 缓存 (MSAdSDK)",
        "zjadsdkcache": "广告 SDK 缓存 (ZJAdSDK)",
        "roipadsdk": "广告 SDK 缓存 (ROIPAdSDK)",
        "flinkadimagecaches": "广告图片缓存 (FLinkAD)",
        "ad_image_cache_incentive": "广告图片缓存",
        "ad_cache_path": "广告缓存路径",
        "adcached": "广告缓存 (AdCached)",
        // "launchads": "开屏广告缓存 (LaunchAds)",  // ← 重复 key（与上面 159 行 "launchads" 冲突），Swift 字典字面量重复 key 会 fatalError 崩溃，已注释移除
        "emklaunchad": "开屏广告 (EMKLaunchAD)",
        "xcspalshadcache": "开屏广告缓存 (XCSpalshAdCache)",
    ]

    /// 扩充广告 SDK / 开屏缓存目录名表（v1.9.15）。与上表分开存放、用 `??` 合并查询：
    /// Swift 字典字面量里出现重复 key 会直接 fatalError（v1.9.10 踩过的坑），拆表最安全。
    static let adDirectoryNamesExtra: [String: String] = [
        "buadsdkcache": "穿山甲广告缓存 (BUAdSDK)",
        "buaddownload": "穿山甲广告素材下载",
        "csjad": "穿山甲广告 (CSJAd)",
        "csjsplash": "穿山甲开屏广告 (CSJSplash)",
        "csjcache": "穿山甲广告缓存 (CSJCache)",
        "ttadsplash": "穿山甲开屏缓存 (TTAdSplash)",
        "ttadcache": "穿山甲广告缓存 (TTAdCache)",
        "pangle": "穿山甲 Pangle",
        "pangrowth": "穿山甲 Pangle (Pangrowth)",
        "gromore": "GroMore 聚合广告",
        "gmadsdk": "GroMore 广告 SDK",
        "abuadsdk": "聚合广告 SDK (ABUAdSDK)",
        "budownload": "穿山甲素材下载",
        "gdtad": "腾讯优量汇 (GDTAd)",
        "gdtsdk": "腾讯优量汇 SDK",
        "gdtsplashcache": "优量汇开屏缓存",
        "gdtimg": "优量汇广告图片缓存",
        "gdtvideo": "优量汇广告视频缓存",
        "tad": "腾讯广告 (TAD)",
        "tadsplash": "腾讯广告开屏缓存",
        "qqad": "腾讯广告缓存 (QQAd)",
        "mqqad": "腾讯广告缓存 (MQQAd)",
        "qad": "腾讯视频 QAD 广告缓存",
        "qadcache": "腾讯视频 QAD 广告缓存",
        "baidumobads": "百度百青藤广告 (BaiduMobAds)",
        "baiduad": "百度广告缓存",
        "mobads": "百度移动广告 (MobAds)",
        "bdsplash": "百度开屏广告缓存",
        "bdadcache": "百度广告缓存",
        "ksad": "快手广告 (KSAd)",
        "kssplash": "快手开屏广告缓存",
        "kuaishouad": "快手广告缓存",
        "kwad": "快手联盟 (Kwad)",
        "ksadimage": "快手广告图片缓存",
        "awemesplash": "抖音开屏缓存 (AwemeSplash)",
        "douyinad": "抖音广告缓存",
        "douyinsplash": "抖音开屏广告缓存",
        "toutiaoad": "今日头条广告缓存",
        "tanx": "阿里妈妈 Tanx 广告",
        "tanxadcache": "阿里妈妈 Tanx 广告缓存",
        "alimamaad": "阿里妈妈广告缓存",
        "tbadsdk": "淘宝广告 SDK",
        "taobaoad": "淘宝广告缓存",
        "alipayad": "支付宝广告缓存",
        "pddad": "拼多多广告缓存",
        "pinduoduo_ad": "拼多多广告缓存",
        "jdadsplash": "京东开屏广告缓存",
        "jadsplash": "京东直投开屏缓存 (JAD)",
        "jadsdk": "京东直投广告 SDK",
        "mtsplashad": "美团开屏广告缓存",
        "mtsplash": "美团开屏广告缓存",
        "dpsplash": "大众点评开屏广告缓存",
        "meituanad": "美团广告缓存",
        "elemead": "饿了么广告缓存",
        "iqiyiad": "爱奇艺广告缓存",
        "qiyiad": "爱奇艺广告缓存",
        "mgtvad": "芒果 TV 广告缓存",
        "youkuad": "优酷广告缓存",
        "youkusplash": "优酷开屏广告缓存",
        "biliad": "B站广告缓存",
        "bilisplashad": "B站开屏广告缓存",
        "cloudmusicad": "网易云音乐广告缓存",
        "neteasead": "网易广告缓存",
        "kugouad": "酷狗广告缓存",
        "kuwoad": "酷我广告缓存",
        "zhihuad": "知乎广告缓存",
        "xhsad": "小红书广告缓存",
        "xinginad": "小红书广告缓存",
        "weiboad": "微博广告缓存",
        "wbsplash": "微博开屏缓存",
        "tiebaad": "贴吧广告缓存",
        "hupuad": "虎扑广告缓存",
        "doubanad": "豆瓣广告缓存",
        "ximalayaad": "喜马拉雅广告缓存",
        "xmlyad": "喜马拉雅广告缓存",
        "coolapkad": "酷安广告缓存",
        "smzdmad": "什么值得买广告缓存",
        "xunleiad": "迅雷广告缓存",
        "baidunetdiskad": "百度网盘广告缓存",
        "applovinmax": "AppLovin MAX 广告缓存",
        "maxad": "AppLovin MAX 广告缓存",
        "vunglead": "Vungle 广告缓存",
        "inmobiad": "InMobi 广告缓存",
        "ironsourcead": "ironSource 广告缓存",
        "chartboostad": "Chartboost 广告缓存",
        "admob": "Google AdMob 缓存",
        "gadsdk": "Google AdMob SDK",
        "fyberad": "Fyber 广告缓存",
        "tapjoyad": "Tapjoy 广告缓存",
        "mintegralad": "Mintegral 广告缓存",
        "mtgsdk": "Mintegral SDK (MTG)",
        "sigmobad": "Sigmob 广告缓存",
        "beiziadcache": "倍孜广告缓存",
        "octopusadcache": "章鱼广告缓存",
        "toponad": "TopOn 广告缓存",
        "tradplusad": "TradPlus 广告缓存",
        "anythinkad": "TopOn 广告缓存",
        "appopenad": "应用开屏广告缓存",
        "appopenads": "应用开屏广告缓存",
        "appopenadcache": "应用开屏广告缓存",
        "opensplash": "开屏广告缓存",
        "opensplashad": "开屏广告缓存",
        "splashscreen": "开屏广告缓存",
        "splashcache": "开屏广告缓存",
        "splashimagecache": "开屏广告图片缓存",
        "splashvideocache": "开屏广告视频缓存",
        "splashresource": "开屏广告资源缓存",
        "splashadimage": "开屏广告图片缓存",
        "splashadvideo": "开屏广告视频缓存",
        "launchadimage": "启动广告图片缓存",
        "launchadvideo": "启动广告视频缓存",
        "startupadcache": "启动广告缓存",
        "bootadcache": "开机广告缓存",
        "adpreload": "广告预加载缓存",
        "adpreloadcache": "广告预加载缓存",
        "adimagecache": "广告图片缓存",
        "advideocache": "广告视频缓存",
        "adresourcecache": "广告资源缓存",
        "admaterial": "广告素材缓存",
        "admaterials": "广告素材缓存",
        "adassets": "广告素材缓存",
        "adconfig": "广告配置缓存",
        "adconfigs": "广告配置缓存",
        "adconfigcache": "广告配置缓存",
        "adbidding": "广告竞价缓存 (AdBidding)",
        "adbiddingcache": "广告竞价缓存",
        "adx": "广告交易缓存 (ADX)",
        "adxcache": "广告交易缓存 (ADX)",
        "interstitialcache": "插屏广告缓存",
        "rewardedvideocache": "激励视频广告缓存",
        "rewardedcache": "激励视频广告缓存",
        "nativeadcache": "原生广告缓存",
        "banneradcache": "横幅广告缓存",
        "feedadcache": "信息流广告缓存",
        "adfeedcache": "信息流广告缓存",
        "ad_cache_dir": "广告缓存目录",
    ]

    /// 目录名前缀（SDK 目录常带版本号/随机后缀，用前缀匹配）
    static let adDirectoryPrefixes: [(prefix: String, label: String)] = [
        ("com.csj", "穿山甲广告 SDK (CSJ)"),
        ("com.bytedance.gromore", "GroMore 聚合广告"),
        ("com.apangle", "穿山甲 Pangle"),
        ("com.anythink", "TopOn 聚合广告"),
        ("com.tradplus", "TradPlus 聚合广告"),
        ("com.mintegral", "Mintegral 广告"),
        ("com.ubix", "优比客思广告 (UBiX)"),
        ("com.vungle", "Vungle 广告"),
        ("beizi", "倍孜广告 (BeiZi)"),
        ("all_ad_gif", "什么值得买广告 GIF 缓存"),
        ("guoguo_guide_ads", "菜鸟引导广告缓存"),
    ]

    /// 扩充目录名前缀表（v1.9.15）
    static let adDirectoryPrefixesExtra: [(prefix: String, label: String)] = [
        ("com.kwad", "快手联盟 (Kwad)"),
        ("com.kuaishou.ad", "快手广告"),
        ("com.bytedance.pangle", "穿山甲 Pangle"),
        ("com.bytedance.ad", "字节广告"),
        ("com.gdt", "腾讯优量汇 (GDT)"),
        ("com.qq.ad", "腾讯广告"),
        ("com.baidu.mobads", "百度百青藤 (MobAds)"),
        ("com.baidu.ad", "百度广告"),
        ("com.sigmob", "Sigmob 广告"),
        ("com.beizi", "倍孜广告 (BeiZi)"),
        ("com.octopus", "章鱼广告 (Octopus)"),
        ("com.jadyun", "京东直投 (JADYun)"),
        ("com.tanx", "阿里妈妈 Tanx"),
        ("com.alimama", "阿里妈妈广告"),
        ("com.applovin", "AppLovin 广告"),
        ("com.google.admob", "Google AdMob"),
        ("com.unity3d.ads", "Unity Ads"),
        ("com.ironsource", "ironSource 广告"),
        ("com.inmobi", "InMobi 广告"),
        ("com.chartboost", "Chartboost 广告"),
        ("com.tapjoy", "Tapjoy 广告"),
        ("com.fyber", "Fyber 广告"),
        ("com.pangle", "穿山甲 Pangle"),
        ("gdt_", "腾讯优量汇 (GDT)"),
        ("csj_", "穿山甲 (CSJ)"),
        ("ksad_", "快手广告 (KSAd)"),
        ("pangle_", "穿山甲 Pangle"),
        ("splash_ad", "开屏广告缓存"),
        ("splashad", "开屏广告缓存"),
        ("launch_ad", "启动广告缓存"),
        ("launchad", "启动广告缓存"),
        ("app_open_ad", "应用开屏广告缓存"),
        ("open_ad", "开屏广告缓存"),
        ("ad_splash", "开屏广告缓存"),
        ("adsplash", "开屏广告缓存"),
    ]

    // MARK: - 泛匹配：单文件广告配置

    /// lowercased 精确文件名 → 展示名
    static let adConfigFileNames: [String: String] = [
        "splash_ad.json": "开屏广告配置 (JSON)",
        "splashad.json": "开屏广告配置 (JSON)",
        "splash_ads.json": "开屏广告配置 (JSON)",
        "splash_cache.json": "开屏广告索引 (JSON)",
        "launch_ad.json": "启动广告配置 (JSON)",
        "launchad.json": "启动广告配置 (JSON)",
        "open_screen_ad.json": "开屏广告配置 (JSON)",
        "ad_splash.json": "开屏广告配置 (JSON)",
        "wb_splash_ad.json": "微博开屏配置 (JSON)",
        "splash_ad.plist": "开屏广告配置 (Plist)",
        "splashad.plist": "开屏广告配置 (Plist)",
        "launch_ad.plist": "启动广告配置 (Plist)",
        "xhlaunchad.plist": "XHLaunchAd 配置 (Plist)",
        "ad_splash.plist": "开屏广告配置 (Plist)",
        "wb_ad_cache.plist": "微博广告配置 (Plist)",
        "__safedk_ads_dict.plist": "快手 safedk 广告配置 (Plist)",
        "launchadsdata.plist": "什么值得买开屏配置 (Plist)",
    ]

    /// 配置文件名前缀（带版本/随机后缀的广告配置）
    static let adConfigFilePrefixes: [(prefix: String, label: String)] = [
        ("__safedk_", "快手 safedk 广告配置"),
        ("appsetting.com.anythink", "TopOn 广告配置"),
        ("com.anythink.", "TopOn 广告配置"),
        ("csj_dynamiclayouttemplate", "穿山甲动态布局模板"),
    ]

    /// 扩充广告配置文件名表（v1.9.15）
    static let adConfigFileNamesExtra: [String: String] = [
        "splash_config.json": "开屏广告配置 (JSON)",
        "splashad_config.json": "开屏广告配置 (JSON)",
        "splash_ad_config.json": "开屏广告配置 (JSON)",
        "splashadconfig.plist": "开屏广告配置 (Plist)",
        "splash_config.plist": "开屏广告配置 (Plist)",
        "ad_config.json": "广告配置 (JSON)",
        "adconfig.json": "广告配置 (JSON)",
        "ad_config.plist": "广告配置 (Plist)",
        "ad_config_cache.json": "广告配置缓存 (JSON)",
        "ad_splash_config.json": "开屏广告配置 (JSON)",
        "launch_config.json": "启动广告配置 (JSON)",
        "launchad_config.json": "启动广告配置 (JSON)",
        "launch_ad_config.plist": "启动广告配置 (Plist)",
        "open_ad.json": "开屏广告配置 (JSON)",
        "openad.json": "开屏广告配置 (JSON)",
        "openscreenad.plist": "开屏广告配置 (Plist)",
        "splash_cache.plist": "开屏广告缓存索引 (Plist)",
        "splash_ads.plist": "开屏广告配置 (Plist)",
        "ad_cache.plist": "广告缓存索引 (Plist)",
        "adcache.plist": "广告缓存索引 (Plist)",
        "ad_splash_cache.json": "开屏广告缓存 (JSON)",
        "splashad_cache.json": "开屏广告缓存 (JSON)",
        "gdt_splash_config.json": "优量汇开屏配置 (JSON)",
        "csj_splash_config.json": "穿山甲开屏配置 (JSON)",
        "ks_splash_config.json": "快手开屏配置 (JSON)",
        "bd_splash_config.json": "百度开屏配置 (JSON)",
    ]

    /// 扩充广告配置文件名前缀表（v1.9.15）
    static let adConfigFilePrefixesExtra: [(prefix: String, label: String)] = [
        ("splash_ad_config", "开屏广告配置"),
        ("splashad_config", "开屏广告配置"),
        ("splash_config", "开屏广告配置"),
        ("splashad_", "开屏广告配置"),
        ("ad_splash_config", "开屏广告配置"),
        ("ad_config", "广告配置"),
        ("adconfig", "广告配置"),
        ("launch_ad_config", "启动广告配置"),
        ("launchad_config", "启动广告配置"),
        ("splash_cache", "开屏广告缓存索引"),
    ]

    static let adConfigPatternExtensions: Set<String> = ["json", "plist"]

    // MARK: - per-app 精确路径（bundleID → 候选路径）

    struct PerAppPath {
        let relativePath: String
        let label: String
        let risky: Bool
    }

    static let perAppPathsBase: [String: [PerAppPath]] = [
        "com.sina.weibo": [
            .init(relativePath: "Documents/wb_ad_cache", label: "微博开屏广告缓存", risky: false),
            .init(relativePath: "Library/Caches/wb_ad_cache", label: "微博开屏广告缓存", risky: false),
            .init(relativePath: "Documents/WBAdCache", label: "微博广告素材缓存", risky: false),
            .init(relativePath: "Library/Caches/WBAdCache", label: "微博广告素材缓存", risky: false),
            .init(relativePath: "Library/Caches/wbad_splash", label: "微博开屏素材", risky: false),
        ],
        "com.sina.weibolite": [
            .init(relativePath: "Documents/wb_ad_cache", label: "微博轻享版广告缓存", risky: false),
            .init(relativePath: "Library/Caches/wb_ad_cache", label: "微博轻享版广告缓存", risky: false),
            .init(relativePath: "Library/Caches/WBAdCache", label: "微博轻享版广告缓存", risky: false),
        ],
        "com.zhihu.ios": [
            .init(relativePath: "Library/Caches/ZHAdCache", label: "知乎开屏广告缓存", risky: false),
            .init(relativePath: "Library/Caches/ZHSplashAd", label: "知乎开屏广告", risky: false),
            .init(relativePath: "Documents/ZHAdCache", label: "知乎广告缓存", risky: false),
            .init(relativePath: "Library/Caches/LaunchAdCache", label: "知乎启动广告缓存", risky: false),
        ],
        "com.netease.cloudmusic": [
            .init(relativePath: "Library/Caches/NEAdCache", label: "网易云开屏广告缓存", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "网易云广告缓存", risky: false),
            .init(relativePath: "Documents/AdCache", label: "网易云广告缓存", risky: false),
        ],
        "com.tencent.qqmusic": [
            .init(relativePath: "Library/Caches/QMAdCache", label: "QQ音乐开屏广告缓存", risky: false),
            .init(relativePath: "Documents/QMAdCache", label: "QQ音乐广告缓存", risky: false),
            .init(relativePath: "Library/Caches/TADCache", label: "QQ音乐腾讯广告缓存 (TAD)", risky: false),
        ],
        "tv.danmaku.bilianime": [
            .init(relativePath: "Library/Caches/SplashAd", label: "B站开屏广告缓存", risky: false),
            .init(relativePath: "Library/Caches/BiliSplashAd", label: "B站开屏广告", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "B站开屏广告", risky: false),
        ],
        "com.bilibili.app.in": [
            .init(relativePath: "Library/Caches/SplashAd", label: "B站国际版开屏广告", risky: false),
        ],
        "com.xingin.discover": [
            .init(relativePath: "Library/Caches/XYAdCache", label: "小红书广告缓存", risky: false),
            .init(relativePath: "Library/Caches/XHSSplashAd", label: "小红书开屏广告", risky: false),
        ],
        "com.taobao.taobao4iphone": [
            .init(relativePath: "Documents/TBDocuments/bootImagebiz", label: "淘宝开屏启动配置 (bootImagebiz)", risky: true),
            .init(relativePath: "Documents/TBDocuments/bootImageDoc", label: "淘宝开屏启动缓存 (bootImageDoc)", risky: true),
            .init(relativePath: "Documents/TBDocuments/bootImagesDoc", label: "淘宝开屏启动缓存 (bootImagesDoc)", risky: true),
            .init(relativePath: "Library/Caches/TanxAd", label: "淘宝阿里妈妈 Tanx 广告", risky: false),
            .init(relativePath: "Library/Caches/TanxSDK", label: "淘宝阿里妈妈 Tanx SDK", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "淘宝开屏广告", risky: false),
        ],
        "com.taobao.fleamarket": [
            .init(relativePath: "Library/Caches/TanxAd", label: "闲鱼 Tanx 广告缓存", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "闲鱼开屏广告", risky: false),
        ],
        "com.360buy.jdmobile": [
            .init(relativePath: "Library/Caches/startADImage", label: "京东开屏广告图片", risky: false),
            .init(relativePath: "Library/Caches/JADYun", label: "京东直投广告 SDK", risky: false),
            .init(relativePath: "Library/Caches/JDAdSDK", label: "京东广告 SDK", risky: false),
        ],
        "com.jingdong.app.mall": [
            .init(relativePath: "Library/Caches/startADImage", label: "京东开屏广告图片", risky: false),
            .init(relativePath: "Library/Caches/JADYun", label: "京东直投广告 SDK", risky: false),
            .init(relativePath: "Library/Caches/JDAdSDK", label: "京东广告 SDK", risky: false),
        ],
        "com.meituan.imeituan": [
            .init(relativePath: "Library/Caches/MTSplashAd", label: "美团开屏广告", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "美团开屏广告缓存", risky: false),
        ],
        "com.dianping.dpscope": [
            .init(relativePath: "Documents/splashes_new", label: "大众点评开屏广告", risky: false),
            .init(relativePath: "Library/Caches/DPSplashAd", label: "大众点评开屏广告", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "大众点评广告缓存", risky: false),
        ],
        "cn.10086.app": [
            .init(relativePath: "Library/DownloadCenter", label: "中国移动开屏与推广素材", risky: false),
        ],
        "com.tencent.live4iphone": [
            .init(relativePath: "Library/Caches/QAD/PreloadImageAdOrderCache", label: "腾讯视频 QAD 预加载广告", risky: true),
            .init(relativePath: "Library/Caches/QAD/QADWatchHistoryAdCache", label: "腾讯视频 QAD 历史广告缓存", risky: true),
            .init(relativePath: "Library/Caches/QAD/maxViewAdCacheFolderName", label: "腾讯视频 QAD 开屏闪屏广告", risky: true),
            .init(relativePath: "Library/Caches/TAD/PushAdPendantCache", label: "腾讯视频 TAD 挂件推送广告", risky: true),
            .init(relativePath: "Library/Caches/TADCache", label: "腾讯视频 TAD 广告缓存", risky: false),
            .init(relativePath: "Documents/TADCache", label: "腾讯视频 TAD 文档广告缓存", risky: false),
        ],
        "com.dragon.read": [
            .init(relativePath: "Documents/TTAdSplashSimpleCache", label: "番茄小说开屏广告缓存", risky: false),
        ],
        "ctrip.com": [
            .init(relativePath: "Library/Caches/LoadingImages", label: "携程开屏启动图缓存", risky: false),
        ],
        "ctrip.wireless": [
            .init(relativePath: "Library/Caches/LoadingImages", label: "携程开屏启动图缓存", risky: false),
        ],
        "com.autonavi.amap": [
            .init(relativePath: "Library/Caches/AmapSplashAd", label: "高德开屏广告", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "高德广告缓存", risky: false),
        ],
        "com.baidu.BaiduMobile": [
            .init(relativePath: "Library/Caches/BaiduMobAd", label: "百度百青藤广告", risky: false),
            .init(relativePath: "Library/Caches/BDAdCache", label: "百度开屏广告缓存", risky: false),
        ],
        "com.baidu.tieba": [
            .init(relativePath: "Library/Caches/BaiduMobAd", label: "贴吧百青藤广告", risky: false),
            .init(relativePath: "Library/Caches/TBAdCache", label: "贴吧广告缓存", risky: false),
        ],
        "com.baidu.netdisk": [
            .init(relativePath: "Library/Caches/BaiduMobAd", label: "网盘百青藤广告", risky: false),
            .init(relativePath: "Library/Caches/BDSplashAd", label: "网盘开屏广告", risky: false),
        ],
        "com.gemd.iting": [
            .init(relativePath: "Library/Caches/XMLYAdCache", label: "喜马拉雅广告缓存", risky: false),
            .init(relativePath: "Documents/XMLYAdCache", label: "喜马拉雅广告缓存", risky: false),
        ],
        "com.hupu.games": [
            .init(relativePath: "Library/Caches/HupuAdCache", label: "虎扑开屏广告", risky: false),
        ],
        "com.douban.frodo": [
            .init(relativePath: "Library/Caches/DoubanAdCache", label: "豆瓣开屏广告", risky: false),
        ],
        "com.cainiao.cnwireless": [
            .init(relativePath: "Library/Caches/com.pinterest.PINDiskCache.CNLaunchSplashFileDiskCache", label: "菜鸟开屏广告缓存", risky: false),
        ],
        "com.bilibili.inter": [
            .init(relativePath: "Documents/BrandSplash", label: "B站品牌开屏广告", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "B站开屏广告缓存", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "B站开屏广告", risky: false),
        ],
        "com.xunlei.mvideo": [
            .init(relativePath: "Documents/XCSpalshAdCache", label: "迅雷开屏广告缓存", risky: false),
            .init(relativePath: "Documents/splash", label: "迅雷开屏广告", risky: false),
        ],
        "com.smzdm.client.ios": [
            .init(relativePath: "Documents/LaunchAds", label: "什么值得买开屏广告", risky: false),
            .init(relativePath: "Documents/LaunchAdsData.plist", label: "什么值得买开屏配置", risky: false),
        ],
        "me.ele.ios.eleme": [
            .init(relativePath: "Documents/EMKLaunchAD", label: "饿了么开屏广告", risky: false),
            .init(relativePath: "Documents/ImagePreloadCache", label: "饿了么开屏预加载缓存", risky: false),
        ],
        "com.ss.iphone.ugc.lifeservices": [
            .init(relativePath: "Library/Application Support/AWEGrouponLSSplashImages", label: "抖省省开屏广告图片", risky: false),
        ],
        "com.meituan.itakeaway": [
            .init(relativePath: "Library/Caches/splash", label: "美团外卖开屏广告", risky: false),
        ],
    ]

    /// 扩充 per-app 精确路径（v1.9.15）：用户反馈仍有开屏广告的 App 优先补。
    static let perAppPathsExtra: [String: [PerAppPath]] = [
        "com.baidu.netdisk": [
            .init(relativePath: "Library/Caches/BDAdCache", label: "网盘广告缓存", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "网盘开屏广告", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "网盘开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "网盘广告缓存", risky: false),
        ],
        "com.coolapk.market": [
            .init(relativePath: "Library/Caches/CoolapkAdCache", label: "酷安广告缓存", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "酷安开屏广告", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "酷安开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "酷安广告缓存", risky: false),
            .init(relativePath: "Library/Caches/LaunchAdCache", label: "酷安启动广告缓存", risky: false),
        ],
        "com.youku.iphone": [
            .init(relativePath: "Library/Caches/SplashAd", label: "优酷开屏广告", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "优酷开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "优酷广告缓存", risky: false),
            .init(relativePath: "Library/Caches/YoukuAdCache", label: "优酷广告缓存", risky: false),
            .init(relativePath: "Library/Caches/TanxAd", label: "优酷 Tanx 广告", risky: false),
        ],
        "com.xunlei.mvideo": [
            .init(relativePath: "Library/Caches/XCSpalshAdCache", label: "迅雷开屏广告缓存", risky: false),
            .init(relativePath: "Library/Caches/SplashAd", label: "迅雷开屏广告", risky: false),
            .init(relativePath: "Documents/splash", label: "迅雷开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "迅雷广告缓存", risky: false),
        ],
        "com.chinaunicom.mobilebusiness": [
            .init(relativePath: "Library/Caches/SplashAd", label: "联通开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "联通广告缓存", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "联通开屏广告", risky: false),
        ],
        "com.qiyi.iphone": [
            .init(relativePath: "Library/Caches/SplashAd", label: "爱奇艺开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "爱奇艺广告缓存", risky: false),
            .init(relativePath: "Library/Caches/TanxAd", label: "爱奇艺 Tanx 广告", risky: false),
        ],
        "com.hunantv.imgo.activity": [
            .init(relativePath: "Library/Caches/SplashAd", label: "芒果 TV 开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "芒果 TV 广告缓存", risky: false),
        ],
        "com.ss.iphone.ugc.Aweme": [
            .init(relativePath: "Library/Caches/SplashAd", label: "抖音开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "抖音广告缓存", risky: false),
            .init(relativePath: "Documents/SplashAd", label: "抖音开屏广告", risky: false),
        ],
        "com.jiangjia.gif": [
            .init(relativePath: "Library/Caches/SplashAd", label: "快手开屏广告", risky: false),
            .init(relativePath: "Library/Caches/KSAdSDK", label: "快手广告 SDK 缓存", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "快手广告缓存", risky: false),
        ],
        "com.xunmeng.pinduoduo": [
            .init(relativePath: "Library/Caches/SplashAd", label: "拼多多开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "拼多多广告缓存", risky: false),
        ],
        "com.alipay.iphoneclient": [
            .init(relativePath: "Library/Caches/SplashAd", label: "支付宝开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "支付宝广告缓存", risky: false),
        ],
        "com.xiaojukeji.didi": [
            .init(relativePath: "Library/Caches/SplashAd", label: "滴滴开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "滴滴广告缓存", risky: false),
        ],
        "com.shizhuang.duapp": [
            .init(relativePath: "Library/Caches/SplashAd", label: "得物开屏广告", risky: false),
            .init(relativePath: "Library/Caches/AdCache", label: "得物广告缓存", risky: false),
        ],
    ]

    /// 合并后的 per-app 精确路径表（基础表优先，扩充表补齐）
    static let perAppPaths: [String: [PerAppPath]] = {
        var d = perAppPathsBase
        for (k, v) in perAppPathsExtra {
            if d[k] == nil { d[k] = v } else { d[k]?.append(contentsOf: v) }
        }
        return d
    }()

    /// 显示名映射（缺省回落 identifier 本身）
    static let perAppDisplayNames: [String: String] = [
        "com.sina.weibo": "微博",
        "com.sina.weibolite": "微博轻享版",
        "com.zhihu.ios": "知乎",
        "com.netease.cloudmusic": "网易云音乐",
        "com.tencent.qqmusic": "QQ音乐",
        "tv.danmaku.bilianime": "哔哩哔哩",
        "com.bilibili.app.in": "哔哩哔哩国际版",
        "com.xingin.discover": "小红书",
        "com.taobao.taobao4iphone": "淘宝",
        "com.taobao.fleamarket": "闲鱼",
        "com.360buy.jdmobile": "京东",
        "com.jingdong.app.mall": "京东",
        "com.meituan.imeituan": "美团",
        "com.dianping.dpscope": "大众点评",
        "cn.10086.app": "中国移动",
        "com.tencent.live4iphone": "腾讯视频",
        "com.dragon.read": "番茄小说",
        "ctrip.com": "携程",
        "ctrip.wireless": "携程",
        "com.autonavi.amap": "高德地图",
        "com.baidu.baidumobile": "百度",
        "com.baidu.tieba": "百度贴吧",
        "com.baidu.netdisk": "百度网盘",
        "com.gemd.iting": "喜马拉雅",
        "com.hupu.games": "虎扑",
        "com.douban.frodo": "豆瓣",
        "com.cainiao.cnwireless": "菜鸟",
        "com.smzdm.client.ios": "什么值得买",
        "com.bilibili.inter": "哔哩哔哩",
        "com.xunlei.mvideo": "迅雷",
        "me.ele.ios.eleme": "饿了么",
        "com.ss.iphone.ugc.lifeservices": "抖省省",
        "com.meituan.itakeaway": "美团外卖",
    ]

    // MARK: - 崩溃定位 trace（写 Documents/adlock-trace.log，与 AdLockStore.trace 同文件）
    static func tr(_ s: String) {
        let line = "AD:\(s)\n"
        guard let d = line.data(using: .utf8) else { return }
        let dir = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first ?? NSTemporaryDirectory()
        let path = (dir as NSString).appendingPathComponent("adlock-trace.log")
        let fd = path.withCString { open($0, O_CREAT | O_WRONLY | O_APPEND, 0o644) }
        guard fd >= 0 else { return }
        d.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress, d.count) }
        fsync(fd)
        close(fd)
    }

    // MARK: - 分类启发式（照搬 Erosion）

    /// 目录名像广告/SDK 缓存则返回展示名。先查精确表；否则 token 启发式
    /// 要求含 "ad"/"ads" token + splash/launch/cache/sdk 类修饰 token，
    /// 避免仅含字母 "ad" 的名字（如 Downloads）误报。
    static func classifyDirectory(name: String) -> String? {
        let lower = name.lowercased()
        if neverTouchNames.contains(lower) { return nil }
        if let label = adDirectoryNames[lower] ?? adDirectoryNamesExtra[lower] { return label }
        for p in adDirectoryPrefixes {
            if lower.hasPrefix(p.prefix) { return "\(p.label) (\(name))" }
        }
        for p in adDirectoryPrefixesExtra {
            if lower.hasPrefix(p.prefix) { return "\(p.label) (\(name))" }
        }
        let tokens = boundaryTokens(name)
        let adTokens: Set<String> = ["ad", "ads", "advert", "adverts", "advertise", "advertisement", "adv", "advertising"]
        let hasAd = tokens.contains(where: { adTokens.contains($0) })
        if hasAd {
            let modifiers: Set<String> = [
                "sdk", "splash", "launch", "cache", "banner", "interstitial", "mob", "mobs",
                "video", "image", "img", "res", "resource", "resources", "preload", "open", "screen",
                "startup", "boot", "feed", "native", "reward", "rewarded", "promo", "bidding", "bid",
                "config", "data", "media", "asset", "assets", "material", "materials", "manager", "prefetch",
                "download", "downloads", "fetch", "premium", "promo", "launchscreen", "boot",
            ]
            if tokens.contains(where: { modifiers.contains($0) }) {
                return "广告缓存目录 (\(name))"
            }
        }
        return nil
    }

    /// 文件名像开屏/广告配置则返回展示名
    static func classifyConfigFile(name: String) -> String? {
        let lower = name.lowercased()
        if let label = adConfigFileNames[lower] ?? adConfigFileNamesExtra[lower] { return label }
        for p in adConfigFilePrefixes {
            if lower.hasPrefix(p.prefix) { return "\(p.label) (\(name))" }
        }
        for p in adConfigFilePrefixesExtra {
            if lower.hasPrefix(p.prefix) { return "\(p.label) (\(name))" }
        }
        let ext = (lower as NSString).pathExtension
        guard adConfigPatternExtensions.contains(ext) else { return nil }
        let stem = (lower as NSString).deletingPathExtension
        let tokens = boundaryTokens(stem)
        let adTokens: Set<String> = ["ad", "ads", "advert", "adverts", "advertise", "advertisement", "adv"]
        let hasAd = tokens.contains(where: { adTokens.contains($0) })
        let hasSplash = tokens.contains(where: { ["splash", "launch", "startup", "boot", "openscreen", "open"].contains($0) })
        if hasAd && hasSplash {
            return "开屏广告配置 (\(name))"
        }
        // ad + config/cache 组合（如 ad_config.json 已进精确表，这里兜底带前后缀的变体）
        let hasConfig = tokens.contains(where: { ["config", "cache", "setting", "settings", "preload", "bidding"].contains($0) })
        if hasAd && hasConfig {
            return "广告配置 (\(name))"
        }
        return nil
    }

    /// 按 `_`、`-`、`.`、空格与 ASCII 驼峰边界切 token
    static func boundaryTokens(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        let scalars = Array(raw.unicodeScalars)
        for i in scalars.indices {
            let s = scalars[i]
            if s == "_" || s == "-" || s == "." || s == " " {
                if !current.isEmpty {
                    tokens.append(current.lowercased())
                    current = ""
                }
                continue
            }
            let isUpper = s.value >= 65 && s.value <= 90
            if isUpper, !current.isEmpty {
                let prev = scalars[i - 1]
                let prevIsLower = prev.value >= 97 && prev.value <= 122
                let nextIsLower = i + 1 < scalars.count && scalars[i + 1].value >= 97 && scalars[i + 1].value <= 122
                if prevIsLower || nextIsLower {
                    tokens.append(current.lowercased())
                    current = ""
                }
            }
            current.unicodeScalars.append(s)
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    /// 容器是否必须整体跳过（自身 bundle 前缀防 SideStore 后缀漏网）
    static func shouldSkipContainer(identifier: String, isAppGroup: Bool, selfBundlePrefix: String) -> Bool {
        let lower = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if lower.hasPrefix(selfBundlePrefix) { return true }
        if protectedIdentifiers.contains(lower) { return true }
        if isAppGroup {
            return ignoredAppGroupPrefixes.contains { lower.hasPrefix($0) }
        }
        return lower.hasPrefix("com.apple.")
    }

    // MARK: - 兜底：旧版精确相对路径表（任意容器都匹配）

    static let all: [AdRule] = [
        .init(id: "wb1", label: "微博开屏缓存", relativePath: "Library/Caches/wb_ad_cache", kind: .directory, risky: false),
        .init(id: "wb2", label: "微博开屏缓存 (Documents)", relativePath: "Documents/wb_ad_cache", kind: .directory, risky: false),
        .init(id: "wb3", label: "微博素材缓存", relativePath: "Library/Caches/WBAdCache", kind: .directory, risky: false),
        .init(id: "wb4", label: "微博素材缓存 (Documents)", relativePath: "Documents/WBAdCache", kind: .directory, risky: false),
        .init(id: "wbc", label: "微博开屏配置 (Plist)", relativePath: "Library/Caches/wb_ad_cache.plist", kind: .plistConfig, risky: false),
        .init(id: "zh1", label: "知乎开屏缓存", relativePath: "Library/Caches/ZHAdCache", kind: .directory, risky: false),
        .init(id: "zh2", label: "知乎开屏缓存 (ZHSplashAd)", relativePath: "Library/Caches/ZHSplashAd", kind: .directory, risky: false),
        .init(id: "zh3", label: "知乎开屏缓存 (Documents)", relativePath: "Documents/ZHAdCache", kind: .directory, risky: false),
        .init(id: "ne1", label: "网易云开屏", relativePath: "Library/Caches/NEAdCache", kind: .directory, risky: false),
        .init(id: "ne2", label: "网易通用广告缓存", relativePath: "Library/Caches/AdCache", kind: .directory, risky: false),
        .init(id: "ne3", label: "网易通用广告缓存 (Documents)", relativePath: "Documents/AdCache", kind: .directory, risky: false),
        .init(id: "tx1", label: "腾讯广告缓存 (TAD)", relativePath: "Library/Caches/TADCache", kind: .directory, risky: false),
        .init(id: "jd1", label: "京东开屏图片", relativePath: "Library/Caches/startADImage", kind: .directory, risky: false),
        .init(id: "bd1", label: "百度开屏 (BDSplashAd)", relativePath: "Library/Caches/BDSplashAd", kind: .directory, risky: false),
        .init(id: "cmcc1", label: "移动开屏与推广素材 (DownloadCenter)", relativePath: "Library/DownloadCenter", kind: .directory, risky: false),
        .init(id: "ctrip1", label: "携程启动图缓存", relativePath: "Library/Caches/LoadingImages", kind: .directory, risky: false),
    ]

    /// 通用配置文件名特征
    static let genericConfigNames: [(name: String, format: AdRule.Kind)] = [
        ("splash_cache.json", .jsonConfig),
        ("open_screen_ad.json", .jsonConfig),
        ("wb_splash_ad.json", .jsonConfig),
        ("xhlaunchad.plist", .plistConfig),
    ]
}
