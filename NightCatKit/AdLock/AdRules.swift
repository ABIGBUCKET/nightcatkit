// SPDX-License-Identifier: GPL-3.0-only
//
//  AdRules.swift
//  开屏广告缓存特征表。机制逆向自 Erosion（GPL-3.0）的
//  「开屏广告缓存精准锁死」模块：扫描 App 数据容器与 AppGroup 容器，
//  按已知目录/配置文件特征匹配，清空后以只读权限 + 防重建哨兵锁死。
//
//  两类目标：
//  - .directory：广告 SDK 的开屏图缓存目录 → 清空内容 + chmod 0555 + 哨兵
//  - .config：开屏广告索引/配置文件（JSON/Plist）→ 截断为 0 字节 + chmod 0444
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

    static let all: [AdRule] = [
        // 微博系
        .init(id: "wb1", label: "微博开屏缓存", relativePath: "Library/Caches/wb_ad_cache", kind: .directory, risky: false),
        .init(id: "wb2", label: "微博开屏缓存 (Documents)", relativePath: "Documents/wb_ad_cache", kind: .directory, risky: false),
        .init(id: "wb3", label: "微博素材缓存", relativePath: "Library/Caches/WBAdCache", kind: .directory, risky: false),
        .init(id: "wb4", label: "微博素材缓存 (Documents)", relativePath: "Documents/WBAdCache", kind: .directory, risky: false),
        .init(id: "wb5", label: "微博开屏素材", relativePath: "Library/Caches/wbad_splash", kind: .directory, risky: false),
        .init(id: "wbc", label: "微博开屏配置 (Plist)", relativePath: "Library/Caches/wb_ad_cache.plist", kind: .plistConfig, risky: false),
        // 知乎
        .init(id: "zh1", label: "知乎开屏缓存", relativePath: "Library/Caches/ZHAdCache", kind: .directory, risky: false),
        .init(id: "zh2", label: "知乎开屏缓存 (ZHSplashAd)", relativePath: "Library/Caches/ZHSplashAd", kind: .directory, risky: false),
        .init(id: "zh3", label: "知乎开屏缓存 (Documents)", relativePath: "Documents/ZHAdCache", kind: .directory, risky: false),
        // B 站
        .init(id: "bili1", label: "B站开屏广告", relativePath: "Library/Caches/SplashAd", kind: .directory, risky: false),
        .init(id: "bili2", label: "B站开屏 (BiliSplashAd)", relativePath: "Library/Caches/BiliSplashAd", kind: .directory, risky: false),
        .init(id: "bili3", label: "B站国际版开屏", relativePath: "Documents/SplashAd", kind: .directory, risky: false),
        // 小红书
        .init(id: "xhs1", label: "小红书广告缓存", relativePath: "Library/Caches/XYAdCache", kind: .directory, risky: false),
        .init(id: "xhs2", label: "小红书开屏 (XHSSplashAd)", relativePath: "Library/Caches/XHSSplashAd", kind: .directory, risky: false),
        // 网易系
        .init(id: "ne1", label: "网易云开屏", relativePath: "Library/Caches/NEAdCache", kind: .directory, risky: false),
        .init(id: "ne2", label: "网易通用广告缓存", relativePath: "Library/Caches/AdCache", kind: .directory, risky: false),
        .init(id: "ne3", label: "网易通用广告缓存 (Documents)", relativePath: "Documents/AdCache", kind: .directory, risky: false),
        // 腾讯系
        .init(id: "qq1", label: "QQ音乐广告缓存", relativePath: "Library/Caches/QMAdCache", kind: .directory, risky: false),
        .init(id: "qq2", label: "QQ音乐广告缓存 (Documents)", relativePath: "Documents/QMAdCache", kind: .directory, risky: false),
        .init(id: "tx1", label: "腾讯广告缓存 (TAD)", relativePath: "Library/Caches/TADCache", kind: .directory, risky: false),
        .init(id: "txv1", label: "腾讯视频 QAD 预加载开屏", relativePath: "Library/Caches/QAD/PreloadImageAdOrderCache", kind: .directory, risky: true),
        .init(id: "txv2", label: "腾讯视频 QAD 历史广告", relativePath: "Library/Caches/QAD/QADWatchHistoryAdCache", kind: .directory, risky: true),
        .init(id: "txv3", label: "腾讯视频 QAD 闪屏", relativePath: "Library/Caches/QAD/maxViewAdCacheFolderName", kind: .directory, risky: true),
        .init(id: "txv4", label: "腾讯视频 TAD 挂件推送", relativePath: "Library/Caches/TAD/PushAdPendantCache", kind: .directory, risky: true),
        // 美团 / 点评
        .init(id: "mt1", label: "美团开屏", relativePath: "Library/Caches/MTSplashAd", kind: .directory, risky: false),
        .init(id: "mt2", label: "美团开屏缓存", relativePath: "Library/Caches/Meituan Splash Cache", kind: .directory, risky: false),
        .init(id: "dp1", label: "大众点评开屏", relativePath: "Documents/splashes_new", kind: .directory, risky: false),
        .init(id: "dp2", label: "大众点评开屏 (DPSplashAd)", relativePath: "Library/Caches/DPSplashAd", kind: .directory, risky: false),
        // 京东
        .init(id: "jd1", label: "京东开屏图片", relativePath: "Library/Caches/startADImage", kind: .directory, risky: false),
        .init(id: "jd2", label: "京东直投广告 (JADYun)", relativePath: "Library/Caches/JADYun", kind: .directory, risky: false),
        .init(id: "jd3", label: "京东广告 SDK 缓存", relativePath: "Library/Caches/JDAdSDK", kind: .directory, risky: false),
        // 淘宝 / 闲鱼
        .init(id: "tb1", label: "淘宝开屏配置 (bootImagebiz)", relativePath: "Documents/TBDocuments/bootImagebiz", kind: .jsonConfig, risky: true),
        .init(id: "tb2", label: "淘宝开屏素材 (bootImageDoc)", relativePath: "Documents/TBDocuments/bootImageDoc", kind: .directory, risky: true),
        .init(id: "tb3", label: "淘宝开屏素材 (bootImagesDoc)", relativePath: "Documents/TBDocuments/bootImagesDoc", kind: .directory, risky: true),
        .init(id: "tb4", label: "淘宝/闲鱼 Tanx 广告", relativePath: "Library/Caches/TanxAd", kind: .directory, risky: false),
        .init(id: "tb5", label: "Tanx SDK 缓存", relativePath: "Library/Caches/TanxSDK", kind: .directory, risky: false),
        // 字节系
        .init(id: "tt1", label: "字节广告缓存", relativePath: "Library/Caches/ttadsplashsimplecache", kind: .directory, risky: false),
        .init(id: "tt2", label: "番茄小说开屏 (TTAdSplashSimpleCache)", relativePath: "Documents/TTAdSplashSimpleCache", kind: .directory, risky: false),
        // 百度系
        .init(id: "bd1", label: "百度开屏 (BDSplashAd)", relativePath: "Library/Caches/BDSplashAd", kind: .directory, risky: false),
        .init(id: "bd2", label: "百度广告缓存 (BaiduMobAd)", relativePath: "Library/Caches/BaiduMobAd", kind: .directory, risky: false),
        .init(id: "bd3", label: "贴吧百度广告", relativePath: "Library/Caches/BDAdCache", kind: .directory, risky: false),
        .init(id: "bd4", label: "网盘百度广告", relativePath: "Library/Caches/TBAdCache", kind: .directory, risky: false),
        // 高德
        .init(id: "amap1", label: "高德开屏", relativePath: "Library/Caches/AmapSplashAd", kind: .directory, risky: false),
        // 喜马拉雅
        .init(id: "xmly1", label: "喜马拉雅广告缓存", relativePath: "Library/Caches/XMLYAdCache", kind: .directory, risky: false),
        .init(id: "xmly2", label: "喜马拉雅广告缓存 (Documents)", relativePath: "Documents/XMLYAdCache", kind: .directory, risky: false),
        // 虎扑 / 豆瓣
        .init(id: "hupu1", label: "虎扑开屏", relativePath: "Library/Caches/HupuAdCache", kind: .directory, risky: false),
        .init(id: "douban1", label: "豆瓣开屏", relativePath: "Library/Caches/DoubanAdCache", kind: .directory, risky: false),
        // 菜鸟 / 移动
        .init(id: "cn1", label: "菜鸟开屏 (CNLaunchSplash)", relativePath: "Library/Caches/com.pinterest.pindiskcache.cnlaunchsplashfilediskcache", kind: .directory, risky: false),
        .init(id: "cmcc1", label: "移动开屏与推广素材 (DownloadCenter)", relativePath: "Library/DownloadCenter", kind: .directory, risky: false),
        // 携程
        .init(id: "ctrip1", label: "携程启动图缓存", relativePath: "Library/Caches/LoadingImages", kind: .directory, risky: false),
        // 通用 SDK 缓存
        .init(id: "xh1", label: "XHLaunchAd 通用缓存", relativePath: "Library/Caches/LaunchAdCache", kind: .directory, risky: false),
        .init(id: "jw1", label: "JWLaunchAd 通用缓存", relativePath: "Library/Caches/JWLaunchAdCache", kind: .directory, risky: false),
        // === 扩充（源自 Erosion 修复版 muzifafa/adlock-hotd0g 规则表）===
        .init(id: "zh4", label: "知乎启动广告缓存 (LaunchAdCache)", relativePath: "Library/Caches/LaunchAdCache", kind: .directory, risky: false),
        .init(id: "mt3", label: "美团开屏 (SplashAd)", relativePath: "Library/Caches/SplashAd", kind: .directory, risky: false),
        .init(id: "dp3", label: "大众点评开屏 (SplashAd)", relativePath: "Library/Caches/SplashAd", kind: .directory, risky: false),
        .init(id: "tb6", label: "淘宝开屏 (Documents SplashAd)", relativePath: "Documents/SplashAd", kind: .directory, risky: false),
        .init(id: "tx1b", label: "腾讯广告缓存 TAD (Documents)", relativePath: "Documents/TADCache", kind: .directory, risky: false),
        .init(id: "bd2b", label: "贴吧百青藤 (BaiduMobAd)", relativePath: "Library/Caches/BaiduMobAd", kind: .directory, risky: false),
        .init(id: "amap2", label: "高德开屏 (SplashAd)", relativePath: "Library/Caches/SplashAd", kind: .directory, risky: false),
    ]

    /// 默认种子白名单（已知锁死会闪退的目标的 bundleID 集为空表，
    /// 具体按 App 维度在扫描结果里点选；这里只承载全局跳过规则）。
    static let seededWhitelistBundles: Set<String> = []

    /// 通用配置文件名特征（放在任意容器缓存目录里都识别）
    static let genericConfigNames: [(name: String, format: AdRule.Kind)] = [
        ("splash_cache.json", .jsonConfig),
        ("open_screen_ad.json", .jsonConfig),
        ("wb_splash_ad.json", .jsonConfig),
        ("xhlaunchad.plist", .plistConfig),
    ]
}
