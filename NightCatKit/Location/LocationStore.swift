// SPDX-License-Identifier: GPL-3.0-only
//
//  LocationStore.swift
//  虚拟定位会话编排（对应 Reloc 的 AccessoryLocationSession / LiveLocationBox /
//  BackgroundKeepAlive）：
//  - 定点 / GPX 航线两种模式，按 NMEA 间隔持续注入
//  - 后台保活：background location + 静音音频循环（UIBackgroundModes 已声明）
//  - 抗回弹：持续补发定位帧 + 可选刷新倒计时（对应 Reloc_AntiSnapback）
//  - 停止后恢复真实定位缓存（对应 RestoreLocationRefresh）

import Foundation
import CoreLocation
import AVFoundation
import Combine

@MainActor
final class LocationStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Mode: String, CaseIterable, Identifiable {
        case fixed = "定点"
        case route = "航线"
        case joystick = "摇杆"
        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case idle
        case linking            // 传输/握手/认证进行中
        case ready              // 定位流就绪
        case injecting          // 注入中
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var linkStatus = "未启动"
    @Published private(set) var injectedFrames = 0
    @Published private(set) var lastInjected: Date?
    @Published private(set) var realLocation: CLLocation?
    @Published private(set) var routeProgress: Double = 0
    @Published private(set) var routeTotalMeters: Double = 0

    // 用户设置
    @Published var mode: Mode = .fixed
    @Published var latitude: String = "39.90923"
    @Published var longitude: String = "116.397428"
    @Published var gcj02Input = true          // 输入坐标是 GCJ-02（国内地图拾取）
    @Published var speedMps: Double = 8.0     // 航线速度
    @Published var loopRoute = true
    @Published var nmeaIntervalMs: Double = 1000
    @Published var microJitter = true
    @Published var antiSnapback = true        // 抗回弹（持续补帧）
    @Published var refreshGuideEnabled = true // 注入/停止后自动拉起画中画浮窗指引
    @Published var refreshGuideSeconds: Double = 7

    // 摇杆状态（Reloc 摇杆融合）：方向 0-360（0=北，顺时针）+ 推进速度 + 是否推杆
    @Published var joystickHeading: Double = 0
    @Published var joystickSpeedMps: Double = 4.0
    @Published var joystickMoving = false
    /// 摇杆当前推进到的坐标（WGS-84），供地图展示
    @Published private(set) var joystickPosition: CLLocationCoordinate2D?

    // 收藏坐标
    @Published private(set) var favorites: [LocationFavorite] = []

    struct LocationFavorite: Codable, Equatable {
        var name: String
        var latitude: String
        var longitude: String
        var gcj02: Bool
    }

    private static let favoritesKey = "nightcat.location.favorites.v1"

    private func loadFavorites() {
        guard let data = UserDefaults.standard.data(forKey: Self.favoritesKey),
              let saved = try? JSONDecoder().decode([LocationFavorite].self, from: data) else { return }
        favorites = saved
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: Self.favoritesKey)
        }
    }

    /// 把当前（定点模式表单里的）坐标存入收藏；重名自动加序号。
    func addFavorite(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty
            ? String(format: "%.5f, %.5f", Double(latitude) ?? 0, Double(longitude) ?? 0)
            : trimmed
        var n = finalName
        var i = 2
        while favorites.contains(where: { $0.name == n }) {
            n = "\(finalName) \(i)"
            i += 1
        }
        favorites.append(LocationFavorite(name: n, latitude: latitude,
                                          longitude: longitude, gcj02: gcj02Input))
        saveFavorites()
        LogStore.shared.append("[reloc] 已收藏坐标：\(n)")
    }

    func removeFavorite(_ fav: LocationFavorite) {
        favorites.removeAll { $0.name == fav.name }
        saveFavorites()
    }

    /// 应用收藏：填回定点表单并切到定点模式。
    func applyFavorite(_ fav: LocationFavorite) {
        mode = .fixed
        latitude = fav.latitude
        longitude = fav.longitude
        gcj02Input = fav.gcj02
        LogStore.shared.append("[reloc] 已应用收藏：\(fav.name)")
    }

    private let link = IAP2Link()
    private let locationManager = CLLocationManager()
    private var injectTimer: Timer?
    private var routeTimer: Timer?
    private var route = GPXRoute()
    private var routeMeters = 0.0
    private var audioPlayer: AVAudioPlayer?
    private var realLocationObserver: NSObjectProtocol?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        loadFavorites()
    }

    // MARK: - 生命周期

    func start() {
        guard phase == .idle || isFailed else { return }
        phase = .linking
        injectedFrames = 0
        routeMeters = 0
        LogStore.shared.append("[reloc] 启动虚拟定位（\(mode.rawValue)模式）")

        // 1. 后台保活
        activateKeepAlive()

        // 2. iAP2 链路
        link.start { [weak self] phase in
            DispatchQueue.main.async {
                guard let self else { return }
                self.linkStatus = self.link.statusText
                switch phase {
                case .ready:
                    self.phase = .ready
                    self.beginInjection()
                    // 自动拉起画中画浮窗指引：关定位服务 → 倒计时清缓存 → 重开（对齐 Reloc）
                    if self.refreshGuideEnabled {
                        PiPRefreshGuide.shared.begin(purpose: .activate,
                                                     autoSeconds: Int(self.refreshGuideSeconds))
                    } else {
                        LogStore.shared.append("[reloc] 提示：若地图未切换到注入坐标，请点「浮窗指引刷新定位服务」清系统定位缓存")
                    }
                case .failed(let e):
                    self.phase = .failed(e)
                    self.teardownTimers()
                default:
                    self.linkStatus = self.link.statusText
                }
            }
        } onMessage: { id, _, _ in
            LogStore.shared.append("[iap2] 消息 0x\(String(id, radix: 16))")
        }
    }

    func stop() {
        LogStore.shared.append("[reloc] 停止注入，恢复真实定位")
        teardownTimers()
        deactivateKeepAlive()
        link.stop()
        phase = .idle
        linkStatus = "未启动"
        joystickMoving = false
        joystickPosition = nil
        // 请求一次真实定位刷新系统缓存（对应 RestoreLocationRefresh）
        if CLLocationManager.locationServicesEnabled() {
            locationManager.startUpdatingLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.locationManager.stopUpdatingLocation()
            }
        }
        // 浮窗指引恢复真实 GPS（关定位服务清外设缓存 → 重开）
        if refreshGuideEnabled {
            PiPRefreshGuide.shared.begin(purpose: .restore,
                                         autoSeconds: Int(refreshGuideSeconds))
        }
    }

    var isFailed: Bool {
        if case .failed = phase { return true } else { return false }
    }

    // MARK: - 注入

    private func beginInjection() {
        switch mode {
        case .fixed:
            guard let lat = Double(latitude), let lon = Double(longitude) else {
                phase = .failed("经纬度格式错误")
                return
            }
            var coords: (lat: Double, lon: Double) = (lat, lon)
            if gcj02Input { coords = GCJ02.toWGS84(lat: lat, lon: lon) }
            LogStore.shared.append(String(format: "[reloc] 定点注入 → %.5f, %.5f%@", coords.lat, coords.lon,
                                          gcj02Input ? "（GCJ-02 已转 WGS-84）" : ""))
            let target = CLLocationCoordinate2D(latitude: coords.lat, longitude: coords.lon)
            scheduleInject { [weak self] _ in
                self?.fixedLocation(target)
            }
        case .route:
            guard !route.isEmpty else {
                phase = .failed("请先导入 GPX 航线")
                return
            }
            LogStore.shared.append(String(format: "[reloc] 航线注入 → %@，%.0fm，%.1fm/s%@", route.name, route.totalDistance, speedMps,
                                          loopRoute ? "（循环）" : ""))
            scheduleInject { [weak self] _ in
                self?.routeLocation()
            }
        case .joystick:
            if joystickPosition == nil {
                if let real = realLocation {
                    joystickPosition = real.coordinate
                } else if let lat = Double(latitude), let lon = Double(longitude) {
                    var c: (lat: Double, lon: Double) = (lat, lon)
                    if gcj02Input { c = GCJ02.toWGS84(lat: lat, lon: lon) }
                    joystickPosition = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)
                } else {
                    phase = .failed("摇杆需要起始坐标（先定位或填经纬度）")
                    return
                }
            }
            LogStore.shared.append(String(format: "[reloc] 摇杆注入 → 起点 %.5f, %.5f",
                                          joystickPosition!.latitude, joystickPosition!.longitude))
            scheduleInject { [weak self] _ in
                self?.joystickLocation()
            }
        }
        phase = .injecting
    }

    private func scheduleInject(_ body: @escaping (Timer) -> Void) {
        teardownTimers()
        let interval = max(100, nmeaIntervalMs) / 1000.0
        injectTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true, block: body)
    }

    private func fixedLocation(_ coords: CLLocationCoordinate2D) {
        let jitter = microJitter ? 1.5 : 0.0   // ~1.5m 抖动，模拟真实 GPS 噪声
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(
            latitude: coords.latitude + Double.random(in: -jitter...jitter) / 111_320,
            longitude: coords.longitude + Double.random(in: -jitter...jitter) / (111_320 * cos(coords.latitude * .pi / 180))),
            altitude: 40, horizontalAccuracy: 8, verticalAccuracy: 15,
            course: -1, speed: -1, timestamp: Date())
        pushFrame(loc)
    }

    private func routeLocation() {
        guard !route.isEmpty else { return }
        routeMeters += speedMps * (max(100, nmeaIntervalMs) / 1000.0)
        let total = route.totalDistance
        if routeMeters >= total {
            if loopRoute { routeMeters = 0 } else { routeMeters = total; stopInjectOnly() }
        }
        routeProgress = routeMeters
        let coord = route.position(atMeters: routeMeters, speedMps: speedMps)
        let heading = route.heading(atMeters: routeMeters)
        let jitterOffset = microJitter ? Double.random(in: -1.0...1.0) : 0
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(
            latitude: coord.latitude + jitterOffset / 111_320,
            longitude: coord.longitude + jitterOffset / (111_320 * cos(coord.latitude * .pi / 180))),
            altitude: 40, horizontalAccuracy: 8, verticalAccuracy: 15,
            course: heading, speed: speedMps, timestamp: Date())
        pushFrame(loc)
    }

    private func joystickLocation() {
        guard var pos = joystickPosition else { return }
        if joystickMoving {
            let dt = max(100, nmeaIntervalMs) / 1000.0
            let dist = joystickSpeedMps * dt
            let headingRad = joystickHeading * .pi / 180
            // 1 米纬度 ≈ 1/111320；1 米经度 ≈ 1/(111320·cos(lat))
            let dLat = dist * cos(headingRad) / 111_320
            let dLon = dist * sin(headingRad) / (111_320 * max(0.05, cos(pos.latitude * .pi / 180)))
            pos.latitude += dLat
            pos.longitude += dLon
            joystickPosition = pos
        }
        let jitter = microJitter ? 1.5 : 0.0
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(
            latitude: pos.latitude + Double.random(in: -jitter...jitter) / 111_320,
            longitude: pos.longitude + Double.random(in: -jitter...jitter) / (111_320 * max(0.05, cos(pos.latitude * .pi / 180)))),
            altitude: 40, horizontalAccuracy: 8, verticalAccuracy: 15,
            course: joystickMoving ? joystickHeading : -1,
            speed: joystickMoving ? joystickSpeedMps : -1,
            timestamp: Date())
        pushFrame(loc)
    }

    private func pushFrame(_ location: CLLocation) {
        let frame = NMEAGenerator.frame(location)
        link.sendLocationFrame(frame)
        injectedFrames += 1
        lastInjected = Date()
    }

    private func stopInjectOnly() {
        injectTimer?.invalidate()
        injectTimer = nil
        LogStore.shared.append("[reloc] 航线播完，停止注入（可重新开始或循环）")
    }

    private func teardownTimers() {
        injectTimer?.invalidate(); injectTimer = nil
        routeTimer?.invalidate(); routeTimer = nil
    }

    // MARK: - 航线管理

    /// 直接加载一组航点（地图道路路线规划等来源），并切到航线模式。
    func loadRoute(waypoints newWaypoints: [GPXWaypoint], name: String) {
        guard !newWaypoints.isEmpty else {
            LogStore.shared.append("[reloc] 路线点为空，未加载")
            return
        }
        let newRoute = GPXRoute()
        newRoute.replace(waypoints: newWaypoints, name: name)
        route = newRoute
        routeMeters = 0
        routeProgress = 0
        routeTotalMeters = newRoute.totalDistance
        mode = .route
        LogStore.shared.append("[reloc] 路线已生成：\(name)（\(newWaypoints.count) 点，\(Int(newRoute.totalDistance))m）")
    }

    func loadRoute(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let newRoute = GPXRoute()
            try newRoute.parseGPX(data)
            route = newRoute
            routeMeters = 0
            routeProgress = 0
            routeTotalMeters = newRoute.totalDistance
            LogStore.shared.append("[reloc] 航线已导入：\(route.name)（\(route.waypoints.count) 点，\(Int(route.totalDistance))m）")
        } catch {
            LogStore.shared.append("[reloc] GPX 导入失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 保活

    private func activateKeepAlive() {
        // 后台定位保活（始终监听真实位置，供「还原真实定位」用）
        locationManager.requestAlwaysAuthorization()
        locationManager.startUpdatingLocation()
        // 静音音频保活：合成 1 秒静音 WAV 循环播放
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let url = Self.silentWAVURL()
            audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer?.numberOfLoops = -1
            audioPlayer?.volume = 0.0001
            audioPlayer?.play()
        } catch {
            LogStore.shared.append("[reloc] 音频保活失败（不影响前台注入）：\(error.localizedDescription)")
        }
    }

    private func deactivateKeepAlive() {
        audioPlayer?.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        locationManager.stopUpdatingLocation()
    }

    /// 运行时生成 1 秒静音 WAV。
    private static func silentWAVURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nightcat-silence.wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            let sampleRate = 8000
            let samples = sampleRate
            var pcm = Data(capacity: samples * 2)
            for _ in 0..<samples { pcm.append(contentsOf: [0, 0]) }
            var wav = Data()
            func append(_ s: String) { wav.append(contentsOf: s.utf8) }
            func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
            func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
            append("RIFF"); append32(UInt32(36 + pcm.count)); append("WAVE")
            append("fmt "); append32(16); append16(1); append16(1)
            append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
            append("data"); append32(UInt32(pcm.count)); wav.append(pcm)
            try? wav.write(to: url)
        }
        return url
    }

    // MARK: - CLLocationManager

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.realLocation = locations.last
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 静默：保活期间失败不打扰
    }
}
