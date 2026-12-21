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
    /// 泛匹配最大下探深度（根的直接子项是 depth 1）
    static let shallowScanMaxDepth = 3
    static let appGroupScanMaxDepth = 2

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
    ]

    static let adConfigPatternExtensions: Set<String> = ["json", "plist"]

    // MARK: - per-app 精确路径（bundleID → 候选路径）

    struct PerAppPath {
        let relativePath: String
        let label: String
        let risky: Bool
    }

    static let perAppPaths: [String: [PerAppPath]] = [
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
    ]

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
    ]

    // MARK: - 分类启发式（照搬 Erosion）

    /// 目录名像广告/SDK 缓存则返回展示名。先查精确表；否则 token 启发式
    /// 要求含 "ad"/"ads" token + splash/launch/cache/sdk 类修饰 token，
    /// 避免仅含字母 "ad" 的名字（如 Downloads）误报。
    static func classifyDirectory(name: String) -> String? {
        let lower = name.lowercased()
        if neverTouchNames.contains(lower) { return nil }
        if let label = adDirectoryNames[lower] { return label }
        let tokens = boundaryTokens(name)
        guard tokens.contains("ad") || tokens.contains("ads") else { return nil }
        let modifiers: Set<String> = ["sdk", "splash", "launch", "cache", "banner", "interstitial", "mob"]
        if tokens.contains(where: { modifiers.contains($0) }) {
            return "广告缓存目录 (\(name))"
        }
        return nil
    }

    /// 文件名像开屏/广告配置则返回展示名
    static func classifyConfigFile(name: String) -> String? {
        let lower = name.lowercased()
        if let label = adConfigFileNames[lower] { return label }
        let ext = (lower as NSString).pathExtension
        guard adConfigPatternExtensions.contains(ext) else { return nil }
        let stem = (lower as NSString).deletingPathExtension
        let tokens = boundaryTokens(stem)
        let hasAd = tokens.contains("ad") || tokens.contains("ads")
        let hasSplash = tokens.contains("splash") || tokens.contains("launch")
        if hasAd && hasSplash {
            return "开屏广告配置 (\(name))"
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
