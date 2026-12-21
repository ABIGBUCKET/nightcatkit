// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors
// 基于 Facet / Erosion / GestaltX（均 GPL-3.0）二次开发。
// 目标固定为微信（com.tencent.xin）；容器解析走 GestaltX 的
// GXCustomizationAccess.resolveDataContainer（worse_query + fsgetpath）。
import Foundation
import UIKit

/// 与 GestaltX 的 LaunchArtworkApp 同形（引擎层按此类型工作）。
struct LaunchArtworkApp: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    var byteCount: Int64 = 0
}

enum SoundApps {
    static let wechat = LaunchArtworkApp(id: "com.tencent.xin", name: "微信")

    /// 派生自 GestaltX LaunchArtworkDirectory.validIdentifier（GPL-3.0）。
    static func validIdentifier(_ identifier: String) -> Bool {
        identifier.contains(".") && identifier.utf8.count <= 255 && identifier != "." && identifier != ".."
            && identifier.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46].contains($0) }
    }
}

enum VersionGate {
    /// worse_query 逃逸通道实测可用范围：iOS 27.0 – 27.3 beta 1。
    /// Apple 已在 27.3 beta 2 (24C5049d+) 封堵该通道。
    static var supported: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion == 27
    }
    static var patchedRisk: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion == 27 && v.minorVersion >= 3
    }
    static var label: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let text = "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        if supported { return patchedRisk ? text + "（27.3+ 逃逸可能已被封堵）" : text + " ✓" }
        return text + "（需要 iOS 27.0–27.3b1）"
    }
}

@MainActor
final class WeChatModel: ObservableObject {
    enum Phase: Equatable {
        case idle, resolving
        case ready(path: String, groups: Int)
        case failed(text: String)
    }

    @Published private(set) var phase: Phase = .idle
    private var currentApp: LaunchArtworkApp?

    func reset() {
        phase = .idle
        currentApp = nil
    }

    /// 解析目标 App 的数据容器（提示音引擎按 App 泛化，默认微信）。
    func resolveApp(_ app: LaunchArtworkApp, force: Bool = false) {
        if currentApp == app, case .ready = phase, !force { return }
        if currentApp == app, case .resolving = phase { return }
        currentApp = app
        #if targetEnvironment(simulator)
        phase = .failed(text: "模拟器上无法访问设备数据。")
        #else
        phase = .resolving
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let path = GXCustomizationAccess.resolveDataContainer(for: app.id)
            var groupCount = 0
            if path != nil {
                let groups = GXCustomizationAccess.applicationGroupContainers(for: app.id)
                groupCount = groups.count
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let path {
                    self.phase = .ready(path: path, groups: groupCount)
                    LogStore.shared.append("[ok] \(app.name) 数据容器：\(path)")
                    LogStore.shared.append("[ok] App Group：\(groupCount) 个")
                } else {
                    self.phase = .failed(text: "未能定位 \(app.name) 数据容器。请确认已安装，且系统版本在 iOS 27.0–27.3b1 范围内，然后重试。")
                    LogStore.shared.append("[err] \(app.name) 容器解析失败")
                }
            }
        }
        #endif
    }
}
