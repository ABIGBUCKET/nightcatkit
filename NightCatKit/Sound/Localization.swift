// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 WXSound contributors
// 派生自 GestaltX（GPL-3.0）的 Localization.swift；本项目为中文单语言，
// 引擎层英文错误键在运行时查表翻译，避免引入 .lproj 变体组。
import Foundation

func L(_ key: String) -> String {
    let table: [String: String] = [
        "The files changed. Read again before applying.":
            "文件已发生变化，请重新读取后再操作。",
        "This audio format is not supported.":
            "不支持该音频格式。",
        "Choose notification audio shorter than 30 seconds and smaller than 32 MB.":
            "请选择 30 秒以内且小于 32 MB 的提示音音频。",
        "This format cannot be converted. Import audio with the same format, sample rate and channel count.":
            "该格式无法转换：请导入与原文件格式、采样率、声道数完全一致的音频。",
        "Enter the notification sound's exact filename, including its extension.":
            "请输入提示音的完整文件名（必须包含扩展名）。",
        "The device container could not be located. Read again.":
            "无法定位目标 App 的数据容器，请重新读取。",
        "Device access is unavailable in the Simulator.":
            "模拟器上无法访问设备数据。",
        "A file with this name already exists. Select it from the list to replace it.":
            "已存在同名文件，请在列表中选中它进行替换。",
        "No saved original was found for this sound. The app may have replaced it after the last edit.":
            "没有找到该声音的原始备份。App 可能在上次修改后自行更换了文件。",
        "The original backup is invalid or belongs to another file. It was kept unchanged.":
            "原始备份无效或属于其他文件，已保持不变。",
        "The app replaced this file. Its existing backup was kept.":
            "该文件已被 App 更换，现有备份保留未动。",
        "The archive is invalid or exceeds the size limit.":
            "文件无效或超出大小限制。",
        "Audio replaced.":
            "已替换。来新消息即可验证；未生效就完全退出微信后重试。",
        "Original audio restored.":
            "已还原为原始音频。",
        "The original files could not be backed up.":
            "无法完成写入校验，原始文件未能备份。",
    ]
    return table[key] ?? key
}
