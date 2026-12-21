// SPDX-License-Identifier: GPL-3.0-only
//
//  RootView.swift
//  五个功能页：5G / 状态栏 / 提示音 / 去广告 / 定位。
//  5G 为开屏默认页（用户指定）；布局优化：TabView 平铺，功能页内不再各自套
//  NavigationStack 之外的壳；日志在各页内折叠为「最近 3 条 + 查看全部」。

import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            FiveGTabView()
                .tabItem { Label("5G", systemImage: "5.circle.fill") }
            SignalTabView()
                .tabItem { Label("状态栏", systemImage: "antenna.radiowaves.left.and.right.slash") }
            SoundTabView()
                .tabItem { Label("提示音", systemImage: "bell.badge.fill") }
            AdLockTabView()
                .tabItem { Label("去广告", systemImage: "shield.lefthalf.filled.slash") }
            LocationTabView()
                .tabItem { Label("定位", systemImage: "location.fill") }
        }
    }
}
