// SPDX-License-Identifier: GPL-3.0-only
//
//  LogSection.swift
//  统一日志区：默认只显示最近 3 条（不占页面滚动空间），
//  「查看全部日志」进详情页看完整记录 + 复制按钮。

import SwiftUI

struct LogSection: View {
    @ObservedObject var log = LogStore.shared
    var header: String = "日志"

    var body: some View {
        Section(header) {
            if log.lines.isEmpty {
                Text("暂无记录").foregroundStyle(.secondary)
            } else {
                ForEach(Array(log.lines.suffix(3).reversed()), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                NavigationLink("查看全部日志") {
                    FullLogView()
                }
            }
        }
    }
}

struct FullLogView: View {
    @ObservedObject var log = LogStore.shared
    @State private var copied = false

    var body: some View {
        List {
            Section("全部日志（\(log.lines.count) 条）") {
                ForEach(Array(log.lines.suffix(200).reversed()), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Button {
                    UIPasteboard.general.string = log.lines.joined(separator: "\n")
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制全部日志（诊断用）", systemImage: "doc.on.doc")
                }
            }
        }
        .navigationTitle("日志")
    }
}
