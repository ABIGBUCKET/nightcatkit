// SPDX-License-Identifier: GPL-3.0-only
//
//  GPXRoute.swift
//  GPX 航线解析 + 按速度回放（对应 Reloc 的 GPXParserDelegate / Route /
//  Trajectory：等速推进、可选循环、简短停顿、真实运动微抖）。

import Foundation
import CoreLocation

struct GPXWaypoint: Identifiable, Hashable {
    let id = UUID()
    let lat: Double
    let lon: Double
    let elevation: Double?
}

final class GPXRoute: ObservableObject {
    @Published var name: String = ""
    @Published private(set) var waypoints: [GPXWaypoint] = []

    var isEmpty: Bool { waypoints.isEmpty }

    /// 直接替换航点（用于地图道路路线规划等非 GPX 文件来源）。
    func replace(waypoints newWaypoints: [GPXWaypoint], name newName: String) {
        waypoints = newWaypoints
        name = newName
    }

    /// 估算总里程（米，球面距离累加）。
    var totalDistance: Double {
        guard waypoints.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<waypoints.count {
            total += Self.distance(waypoints[i - 1], waypoints[i])
        }
        return total
    }

    func parseGPX(_ data: Data) throws {
        let parser = GPXParser()
        try parser.parse(data)
        waypoints = parser.waypoints
        if name.isEmpty { name = parser.name ?? "导入航线" }
        guard !waypoints.isEmpty else {
            throw NSError(domain: "com.nightcat.gpx", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "GPX 中没有 trkpt 航点"])
        }
    }

    // MARK: - 回放

    /// 按速度推进，返回当前位置。`progress` 由调用方持有（米）。
    func position(atMeters progress: Double, speedMps: Double) -> CLLocationCoordinate2D {
        guard let first = waypoints.first else { return kCLLocationCoordinate2DInvalid }
        guard waypoints.count > 1 else { return CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon) }
        var remaining = progress
        for i in 1..<waypoints.count {
            let seg = Self.distance(waypoints[i - 1], waypoints[i])
            if remaining <= seg || i == waypoints.count - 1 {
                let frac = seg > 0 ? min(1, remaining / seg) : 0
                let a = waypoints[i - 1], b = waypoints[i]
                return CLLocationCoordinate2D(latitude: a.lat + (b.lat - a.lat) * frac,
                                              longitude: a.lon + (b.lon - a.lon) * frac)
            }
            remaining -= seg
        }
        return CLLocationCoordinate2D(latitude: first.lat, longitude: first.lon)
    }

    /// 航向角（从当前位置指向下一个航点，度，0=正北）。
    func heading(atMeters progress: Double) -> Double {
        guard waypoints.count > 1 else { return 0 }
        var remaining = progress
        for i in 1..<waypoints.count {
            let seg = Self.distance(waypoints[i - 1], waypoints[i])
            if remaining <= seg || i == waypoints.count - 1 {
                return Self.bearing(waypoints[i - 1], waypoints[i])
            }
            remaining -= seg
        }
        return 0
    }

    static func distance(_ a: GPXWaypoint, _ b: GPXWaypoint) -> Double {
        let r = 6371000.0
        let dLat = (b.lat - a.lat) * .pi / 180
        let dLon = (b.lon - a.lon) * .pi / 180
        let la = a.lat * .pi / 180, lb = b.lat * .pi / 180
        let x = pow(sin(dLat / 2), 2) + cos(la) * cos(lb) * pow(sin(dLon / 2), 2)
        return 2 * r * asin(min(1, sqrt(x)))
    }

    static func bearing(_ a: GPXWaypoint, _ b: GPXWaypoint) -> Double {
        let la1 = a.lat * .pi / 180, la2 = b.lat * .pi / 180
        let dLon = (b.lon - a.lon) * .pi / 180
        let y = sin(dLon) * cos(la2)
        let x = cos(la1) * sin(la2) - sin(la1) * cos(la2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}

// MARK: - 解析

final class GPXParser: NSObject, XMLParserDelegate {
    var waypoints: [GPXWaypoint] = []
    var name: String?
    private var inTrkpt = false
    private var lat = 0.0, lon = 0.0, ele: Double?
    private var currentText = ""
    private var inEle = false
    private var inName = false
    private var firstName: String?

    func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else {
            throw NSError(domain: "com.nightcat.gpx", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: parser.parserError?.localizedDescription ?? "GPX 解析失败"])
        }
        if name == nil { name = firstName }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        currentText = ""
        switch elementName {
        case "trkpt", "rtept", "wpt":
            inTrkpt = true
            lat = Double(attributes["lat"] ?? "") ?? 0
            lon = Double(attributes["lon"] ?? "") ?? 0
            ele = nil
        case "ele": inEle = true
        case "name": inName = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        switch elementName {
        case "trkpt", "rtept", "wpt":
            if inTrkpt { waypoints.append(GPXWaypoint(lat: lat, lon: lon, elevation: ele)) }
            inTrkpt = false
        case "ele":
            ele = Double(currentText.trimmingCharacters(in: .whitespacesAndNewlines))
            inEle = false
        case "name":
            if firstName == nil { firstName = currentText.trimmingCharacters(in: .whitespacesAndNewlines) }
            inName = false
        default: break
        }
    }
}
