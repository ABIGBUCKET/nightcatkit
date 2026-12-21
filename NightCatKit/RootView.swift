// SPDX-License-Identifier: GPL-3.0-only
//
//  RootView.swift
//  五个功能页：状态栏 / 提示音 / 5G / 去广告 / 定位。
//  布局优化：TabView 平铺，功能页内不再各自套 NavigationStack 之外的壳；
//  顶部统一展示逃逸通道状态，底部日志按页内折叠。

import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            SignalTabView()
                .tabItem { Label("状态栏", systemImage: "antenna.radiowaves.left.and.right.slash") }
            SoundTabView()
                .tabItem { Label("提示音", systemImage: "bell.badge.fill") }
            FiveGTabView()
                .tabItem { Label("5G", systemImage: "5.circle.fill") }
            AdLockTabView()
                .tabItem { Label("去广告", systemImage: "shield.lefthalf.filled.slash") }
            LocationTabView()
                .tabItem { Label("定位", systemImage: "location.fill") }
        }
    }
}
