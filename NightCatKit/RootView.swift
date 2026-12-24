// SPDX-License-Identifier: GPL-3.0-only
//
//  RootView.swift
//  五个功能页：5G / 状态栏 / 提示音 / 去广告 / 定位。
//  5G 为开屏默认页（用户指定）；布局优化：TabView 平铺，功能页内不再各自套
//  NavigationStack 之外的壳；日志在各页内折叠为「最近 3 条 + 查看全部」。
//  v1.9.14：统一视觉（NCUI）——夜猫靛紫强调色、页面品牌卡、状态圆点行、可折叠须知。

import SwiftUI
import UIKit

struct RootView: View {
    var body: some View {
        TabView {
            FiveGTabView()
                .tabItem { Label("5G", systemImage: "5.circle.fill") }
            SignalTabView()
                .tabItem { Label("状态栏", systemImage: "rectangle.topthird.inset.filled") }
            SoundTabView()
                .tabItem { Label("提示音", systemImage: "bell.badge.fill") }
            AdLockTabView()
                .tabItem { Label("去广告", systemImage: "shield.lefthalf.filled.slash") }
            LocationTabView()
                .tabItem { Label("定位", systemImage: "location.fill") }
        }
        .tint(NCTheme.accent)
    }
}

// MARK: - 夜猫统一视觉（NCUI）

/// 全局配色：与定位页（Reloc）同一套设计语言——蓝 #2B73F5 强调色 + emerald/amber/crimson 语义色。
/// 强调色与语义色直接复用 RelocTheme 的 token，保证全 App 视觉完全一致。
enum NCTheme {
    static let accent = RelocTheme.accent
    static let accentDeep = RelocTheme.accentDeep
    static let emerald = RelocTheme.emerald
    static let amber = RelocTheme.amber
    static let crimson = RelocTheme.crimson

    static var accentGradient: LinearGradient { RelocTheme.accentGradient }
    static var emeraldGradient: LinearGradient { RelocTheme.emeraldGradient }
    static var crimsonGradient: LinearGradient { RelocTheme.crimsonGradient }
}

/// 状态语义：正常 / 注意 / 异常 / 中性（颜色与 Reloc 语义色一致）。
enum NCStatusTone: Equatable {
    case ok, warn, bad, idle

    var color: Color {
        switch self {
        case .ok: return NCTheme.emerald
        case .warn: return NCTheme.amber
        case .bad: return NCTheme.crimson
        case .idle: return .secondary
        }
    }
}

/// 主操作按钮样式：与 Reloc 的渐变 CTA 同款（渐变胶囊 + 触感反馈），用于 List/Form 内的大按钮。
struct NCPrimaryButtonStyle: ButtonStyle {
    var gradient: LinearGradient = NCTheme.accentGradient
    var iconName: String? = nil

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            if let iconName {
                Image(systemName: iconName)
                    .font(.subheadline.weight(.bold))
            }
            configuration.label
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(gradient)
        )
        .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
        .scaleEffect(configuration.isPressed ? 0.97 : 1)
        .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// 主按钮点击统一触感（与 Reloc 一致）。
func NCHapticLight() { RelocTheme.hapticLight() }
func NCHapticMedium() { RelocTheme.hapticMedium() }
func NCHapticSuccess() { RelocTheme.hapticSuccess() }

/// 统一状态行：标题 + 语义圆点 + 值。
struct NCStatusRow: View {
    let title: String
    let value: String
    var tone: NCStatusTone = .idle

    init(_ title: String, _ value: String, tone: NCStatusTone = .idle) {
        self.title = title
        self.value = value
        self.tone = tone
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                if tone != .idle {
                    Circle()
                        .fill(tone.color)
                        .frame(width: 6, height: 6)
                }
                Text(value)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(tone == .idle ? Color.secondary : tone.color)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

/// 页面顶部品牌卡：图标 + 标题 + 一句话说明 + 状态胶囊。
struct NCHeroCard: View {
    let icon: String
    let title: String
    let subtitle: String
    var badge: String? = nil
    var tone: NCStatusTone = .idle

    var body: some View {
        // 顶部品牌大标题卡已移除（用户反馈"最上面那个大标题没必要存在"）；保留类型以兼容各页调用，渲染为空。
        EmptyView()
    }
}

/// 可折叠的须知/风险区：默认收起，减少页面长度。
struct NCNoticeSection: View {
    let title: String
    let items: [String]
    @State private var expanded = false

    init(title: String = "须知与风险", items: [String]) {
        self.title = title
        self.items = items
    }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { pair in
                        Text(pair.element)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 4)
            } label: {
                Label(title, systemImage: "info.circle")
                    .font(.subheadline.weight(.medium))
            }
        }
    }
}
