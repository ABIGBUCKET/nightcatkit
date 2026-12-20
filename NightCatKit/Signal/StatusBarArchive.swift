// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarArchive.swift
//  iOS 27+ ``StatusBarOverrides.archive`` writer — secondary-SIM hide profile.
//
//  Derived from huami1314/Facet (GPL-3.0), Sources/Core/StatusBarArchive.swift,
//  stripped down to the single purpose of this app: hide the secondary
//  cellular status-bar item on iOS 27+ while leaving every other entry
//  untouched (absent entries pass through to live data — verified by
//  GoldenNugget 9.5.1+ and Prognosticate-X hardware research).
//
//  The hide profile is the research-verified "NOSTATUS" shape:
//  secondaryCellularEntry = { enabled: true } with string/status/displayValue/
//  type/rawValue all omitted. On decode they read back as nil/0 and SpringBoard
//  drops the whole secondary cellular item (no name, no bars, no dots).
//
//  The archive must be a *binary* plist: the same graph as XML unarchives the
//  strings fine but SpringBoard normalises its numeric fields to 0.
//

import Foundation

enum StatusBarArchive {
    static let dir = "/private/var/mobile/Library/SpringBoard"
    static let path = dir + "/StatusBarOverrides.archive"
    static let backupDir = dir + "/.hidesecond"
    static let backupPath = backupDir + "/StatusBarOverrides.archive.orig"
    static let statePath = backupDir + "/state.json"

    private static let cellularChain = [
        "STStatusBarDataCellularEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static func classDef(_ name: String, _ chain: [String]) -> BPValue {
        .dict([
            ("$classname", .string(name)),
            ("$classes", .array(chain.map { .string($0) })),
        ])
    }

    /// Builds the hide-secondary archive (binary plist, deterministic bytes).
    static func hideSecondaryData() -> Data {
        var objects: [BPValue] = [.string("$null")]
        func add(_ value: BPValue) -> Int {
            objects.append(value)
            return objects.count - 1
        }

        var classCache: [String: Int] = [:]
        func classUID(_ name: String, _ chain: [String]) -> BPValue {
            if let existing = classCache[name] { return .uid(existing) }
            let idx = add(classDef(name, chain))
            classCache[name] = idx
            return .uid(idx)
        }

        let rootIndex = add(.dict([]))
        let dataIndex = add(.dict([]))

        // The hide entry: enabled=true, everything else omitted. Decoding an
        // omitted key yields nil string / 0 displayValue / 0 status, which
        // SpringBoard renders as "no secondary cellular item at all".
        let hideEntry = add(.dict([
            ("enabled", .bool(true)),
            ("$class", classUID("STStatusBarDataCellularEntry", cellularChain)),
        ]))

        objects[dataIndex] = .dict([
            ("secondaryCellularEntry", .uid(hideEntry)),
            ("$class", classUID("STStatusBarData", ["STStatusBarData", "NSObject"])),
        ])

        var rootPairs: [(String, BPValue)] = [
            ("statusBarData", .uid(dataIndex)),
        ]
        rootPairs.append(("suppressedBackgroundActivityIdentifiers",
                          .uid(add(.dict([
                            ("$class", classUID("NSSet", ["NSSet", "NSObject"])),
                            ("NS.objects", .array([])),
                          ])))))
        rootPairs.append(("$class", classUID(
            "_SBSystemStatusStatusBarOverridesArchiveRecord",
            ["_SBSystemStatusStatusBarOverridesArchiveRecord", "NSObject"])))
        objects[rootIndex] = .dict(rootPairs)

        let archive = BPValue.dict([
            ("$archiver", .string("NSKeyedArchiver")),
            ("$version", .int(100000)),
            ("$top", .dict([("root", .uid(rootIndex))])),
            ("$objects", .array(objects)),
        ])
        return BinaryPlist.encode(archive)
    }

    // MARK: - Read-back diagnostics

    struct SecondaryState: Equatable {
        var entryPresent = false
        var enabled = false
        var name: String?
        /// True when the bytes on disk are byte-identical to this app's hide profile.
        var isOurHideProfile = false
    }

    /// Decodes an existing archive far enough to report the secondary entry.
    /// Returns nil when the data is not a valid archive at all.
    static func secondaryState(from data: Data) -> SecondaryState? {
        guard let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(Record.self, forClassName: "_SBSystemStatusStatusBarOverridesArchiveRecord")
        decoder.setClass(BarData.self, forClassName: "STStatusBarData")
        decoder.setClass(Cellular.self, forClassName: "STStatusBarDataCellularEntry")
        let record = decoder.decodeObject(of: Record.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard decoder.error == nil, let bar = record?.bar else {
            return nil
        }
        var state = SecondaryState()
        if let secondary = bar.secondary {
            state.entryPresent = true
            state.enabled = secondary.enabled
            state.name = secondary.name
        }
        state.isOurHideProfile = (data == hideSecondaryData())
        return state
    }

    @objc(HideSecondStatusBarRecord)
    private final class Record: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let bar: BarData?
        required init?(coder: NSCoder) {
            bar = coder.decodeObject(of: BarData.self, forKey: "statusBarData")
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(HideSecondStatusBarData)
    private final class BarData: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let secondary: Cellular?
        required init?(coder: NSCoder) {
            secondary = coder.decodeObject(of: Cellular.self, forKey: "secondaryCellularEntry")
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(HideSecondStatusBarCellular)
    private final class Cellular: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }
        let enabled: Bool
        let name: String?
        required init?(coder: NSCoder) {
            enabled = coder.decodeBool(forKey: "enabled")
            name = coder.decodeObject(of: NSString.self, forKey: "string") as String?
        }
        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }
}
