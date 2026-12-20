// SPDX-License-Identifier: GPL-3.0-only
//
//  NMEA.swift
//  NMEA 0183 语句合成器（对应 Reloc 的 NMEAGenerator / NMEATelemetrySynthesizer）。
//  locationd 的配件 GPS 通道消费 GGA/RMC/GSA/GSV/VTG 等标准语句。

import Foundation
import CoreLocation

enum NMEAGenerator {
    /// 合成一句 NMEA，附带校验和与 \r\n 结尾。
    private static func sentence(_ body: String) -> String {
        var sum: UInt8 = 0
        for byte in body.utf8 { sum ^= byte }
        return "$\(body)*\(String(sum, radix: 16).uppercased().padding(toLength: 2, withPad: "0", startingAt: 0))\r\n"
    }

    private static func latText(_ lat: Double) -> String {
        let dir = lat >= 0 ? "N" : "S"
        let a = abs(lat)
        let deg = Int(a)
        let min = (a - Double(deg)) * 60
        return String(format: "%02d%07.4f,%@", deg, min, dir)
    }

    private static func lonText(_ lon: Double) -> String {
        let dir = lon >= 0 ? "E" : "W"
        let a = abs(lon)
        let deg = Int(a)
        let min = (a - Double(deg)) * 60
        return String(format: "%03d%07.4f,%@", deg, min, dir)
    }

    private static func utcText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HHmmss.SSS"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    private static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "ddMMyy"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    /// GGA：定位主语句（时间、经纬度、海拔、卫星数、HDOP、差分）。
    static func gga(_ location: CLLocation, satellites: Int) -> String {
        let quality = "1"        // GPS fix
        let hdop = "0.9"
        let alt = String(format: "%.1f,M,0.0,M", location.verticalAccuracy > 0 ? location.altitude : 0)
        return sentence(String(format: "GPGGA,%@,%@,%@,%@,%@,%02d,%02d,%@,%@,,",
                               utcText(location.timestamp),
                               latText(location.coordinate.latitude),
                               lonText(location.coordinate.longitude),
                               "1", "1", quality, max(4, satellites), hdop, alt))
    }

    /// RMC：推荐最小定位信息（含速度与航向，轨道回放关键）。
    static func rmc(_ location: CLLocation) -> String {
        let speedKnots = max(0, location.speed >= 0 ? location.speed : 0) * 1.943844
        let course = location.course >= 0 ? String(format: "%.1f", location.course) : "0.0"
        let status = "A"
        return sentence(String(format: "GPRMC,%@,%@,%@,%@,%@,%@,%@,%@,%@,%@",
                               utcText(location.timestamp), status,
                               latText(location.coordinate.latitude),
                               lonText(location.coordinate.longitude),
                               String(format: "%.2f", speedKnots), course,
                               dateText(location.timestamp), "", "", "A"))
    }

    /// GSA：精度与参与卫星（3D fix）。
    static func gsa(satellites: Int) -> String {
        var prns = Array(repeating: "", count: 12)
        for i in 0..<min(12, satellites) { prns[i] = String(3 + i) }
        return sentence("GPGSA,A,3," + prns.joined(separator: ",") + ",1.4,0.9,1.1")
    }

    /// GSV：可视卫星概览。
    static func gsv(satellites: Int) -> String {
        return sentence(String(format: "GPGSV,1,1,%02d,03,45,100,04,40,120,05,42,080,06,38,140", satellites))
    }

    /// VTG：地面航向与速度。
    static func vtg(_ location: CLLocation) -> String {
        let course = location.course >= 0 ? location.course : 0
        let speedKnots = max(0, location.speed >= 0 ? location.speed : 0) * 1.943844
        return sentence(String(format: "GPVTG,%.1f,T,%.1f,M,%.2f,N,%.2f,K,A", course, course, speedKnots, speedKnots * 1.852))
    }

    /// 一轮完整定位帧（GGA + RMC + GSA + GSV + VTG）。
    static func frame(_ location: CLLocation, satellites: Int = 8) -> Data {
        var out = ""
        out += gga(location, satellites: satellites)
        out += rmc(location)
        out += gsa(satellites: satellites)
        out += gsv(satellites: satellites)
        out += vtg(location)
        return Data(out.utf8)
    }
}

/// GCJ-02（火星坐标）→ WGS-84 的近似逆变换，供从国内地图拾取的坐标使用。
enum GCJ02 {
    static func isOutOfChina(_ lat: Double, _ lon: Double) -> Bool {
        lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271
    }

    static func toWGS84(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        if isOutOfChina(lat, lon) { return (lat, lon) }
        let d = transform(lat: lat, lon: lon)
        return (lat - d.lat, lon - d.lon)   // 单次逆差近似（误差 ~1-2m，足够定位伪装）
    }

    private static func transform(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        let a = 6378245.0
        let ee = 0.00669342162296594323
        var dLat = transformLat(x: lon - 105.0, y: lat - 35.0)
        var dLon = transformLon(x: lon - 105.0, y: lat - 35.0)
        let radLat = lat / 180.0 * Double.pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * Double.pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
        return (dLat, dLon)
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * Double.pi) + 320 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return ret
    }
}
