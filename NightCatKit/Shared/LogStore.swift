// SPDX-License-Identifier: GPL-3.0-only
//
//  LogStore.swift
//  合并版统一日志（原先三个 App 各有一份，通知名统一为 NightCat.worse_query.log）。

import Foundation
import Combine

// 不加 @MainActor：append 会被后台线程/代理回调直接调用，
// 线程安全靠 append 内部的 DispatchQueue.main.async 保证。
final class LogStore: ObservableObject {
    static let shared = LogStore()
    static let logNotification = Notification.Name("NightCat.worse_query.log")

    @Published private(set) var lines: [String] = []
    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: Self.logNotification, object: nil, queue: .main
        ) { [weak self] note in
            if let message = note.userInfo?["message"] as? String { self?.append(message) }
        }
    }

    func append(_ line: String) {
        let stamped = "\(Self.dateFormat.string(from: Date())) \(line)"
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lines.append(stamped)
            if self.lines.count > 300 { self.lines.removeFirst(self.lines.count - 300) }
        }
    }
}
