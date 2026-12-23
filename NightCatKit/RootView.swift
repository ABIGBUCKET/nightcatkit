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

/// 全局配色：原生质感 + 夜猫靛紫强调色（浅色/深色自适应）。
enum NCTheme {
    static let accent = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.60, green: 0.54, blue: 1.00, alpha: 1)
            : UIColor(red: 0.35, green: 0.29, blue: 0.85, alpha: 1)
    })
}

/// 状态语义：正常 / 注意 / 异常 / 中性。
enum NCStatusTone: Equatable {
    case ok, warn, bad, idle

    var color: Color {
        switch self {
        case .ok: return .green
        case .warn: return .orange
        case .bad: return .red
        case .idle: return .secondary
        }
    }
}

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
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [NCTheme.accent, NCTheme.accent.opacity(0.62)],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                    .frame(width: 46, height: 46)
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if let badge, !badge.isEmpty {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tone.color.opacity(0.14), in: Capsule())
                    .foregroundStyle(tone.color)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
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
