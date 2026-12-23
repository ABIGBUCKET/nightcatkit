// SPDX-License-Identifier: GPL-3.0-only
//
//  LocationTab.swift
//  虚拟定位页：定点 / GPX 航线 / 注入状态 / 设置。

import SwiftUI
import CoreLocation
import CoreMedia
import MapKit
import UIKit
import UniformTypeIdentifiers
import AVKit

struct LocationTabView: View {
    @StateObject private var store = LocationStore()
    @ObservedObject private var log = LogStore.shared
    @ObservedObject private var guide = PiPRefreshGuide.shared
    @State private var showGPXPicker = false
    @State private var showMapPicker = false
    @State private var showRoutePlanner = false
    @State private var showFavoriteNameAlert = false
    @State private var favoriteName = ""
    @State private var showAdvanced = false
    @State private var injectionNotice: String?
    @State private var sawInjecting = false

    var body: some View {
        NavigationStack {
            Form {
                heroSection
                statusSection
                modeSection
                parameterSection
                joystickSection
                mapSection
                favoritesSection
                routeSection
                settingsSection
                controlSection
                logSection
                noteSection
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: store.phase) { ph in
                switch ph {
                case .injecting:
                    sawInjecting = true
                    injectionNotice = "注入已开始（\(store.mode.rawValue)模式），坐标流正在推送。已拉起浮窗指引：按小窗提示关闭「定位服务」→ 等倒计时 → 重新打开，注入坐标即全系统生效。"
                case .failed(let e):
                    injectionNotice = "注入失败：\(e)。可重试；若反复失败请看日志页 iAP2 链路状态。"
                case .idle:
                    if sawInjecting {
                        sawInjecting = false
                        injectionNotice = store.refreshGuideEnabled
                            ? "已停止注入。已拉起恢复指引：关闭「定位服务」→ 等倒计时 → 重新打开即可恢复真实 GPS。"
                            : "已停止注入。建议点「浮窗指引刷新定位服务」恢复真实 GPS。"
                    }
                default:
                    break
                }
            }
            .alert("虚拟定位", isPresented: Binding(
                get: { injectionNotice != nil },
                set: { if !$0 { injectionNotice = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(injectionNotice ?? "")
            }
            .alert("收藏当前坐标", isPresented: $showFavoriteNameAlert) {
                TextField("名称（可留空自动取坐标）", text: $favoriteName)
                Button("收藏") {
                    store.addFavorite(name: favoriteName)
                    favoriteName = ""
                }
                Button("取消", role: .cancel) { favoriteName = "" }
            } message: {
                Text("收藏定点表单里当前的经纬度。")
            }
            .fileImporter(isPresented: $showGPXPicker,
                          allowedContentTypes: [UTType.xml, UTType("com.topografix.gpx")].compactMap { $0 },
                          allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let scoped = url.startAccessingSecurityScopedResource()
                    store.loadRoute(from: url)
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
            }
            .sheet(isPresented: $showMapPicker) {
                LocationMapPickerView(latitude: $store.latitude,
                                      longitude: $store.longitude,
                                      gcj02Input: $store.gcj02Input) {
                    store.mode = .fixed
                }
            }
            .sheet(isPresented: $showRoutePlanner) {
                RoutePlannerView { waypoints, name in
                    store.loadRoute(waypoints: waypoints, name: name)
                }
            }
        }
    }

    private var heroSection: some View {
        Section {
            NCHeroCard(icon: "location.fill",
                       title: "虚拟定位",
                       subtitle: "iAP2 硬件定位注入 · 定点 / 摇杆 / 航线",
                       badge: phaseBadge.text,
                       tone: phaseBadge.tone)
        }
    }

    private var phaseBadge: (text: String, tone: NCStatusTone) {
        switch store.phase {
        case .idle: return ("未注入", .idle)
        case .linking: return ("连接中", .warn)
        case .ready: return ("就绪", .ok)
        case .injecting: return ("注入中", .ok)
        case .failed: return ("失败", .bad)
        }
    }

    private var statusSection: some View {
        Section("状态") {
            NCStatusRow("注入状态", phaseText, tone: phaseTone)
            NCStatusRow("iAP2 链路", store.linkStatus,
                        tone: store.phase == .ready || store.phase == .injecting ? .ok : .idle)
            if store.phase == .injecting {
                NCStatusRow("已注入帧", "\(store.injectedFrames)", tone: .idle)
                if let last = store.lastInjected {
                    NCStatusRow("最近一帧", Self.timeText(last), tone: .idle)
                }
            }
            if guide.step != .idle {
                NCStatusRow("浮窗指引", guide.stepText,
                            tone: guide.step == .done ? .ok : (guide.step == .waitOff || guide.step == .countdown || guide.step == .waitOn ? .warn : .idle))
                Text(guide.subheadline)
                    .font(.caption2).foregroundStyle(.secondary)
                if guide.step != .done {
                    Button("结束浮窗指引") { guide.finish() }
                        .font(.footnote)
                }
            }
            if store.mode == .route, store.routeTotalMeters > 0 {
                ProgressView(value: min(1, store.routeProgress / store.routeTotalMeters))
                Text("航线进度 \(Int(store.routeProgress)) / \(Int(store.routeTotalMeters)) m")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var modeSection: some View {
        Section("模式") {
            Picker("模式", selection: $store.mode) {
                ForEach(LocationStore.Mode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private var parameterSection: some View {
        if store.mode == .fixed {
            Section("定点参数") {
                HStack {
                    Text("纬度")
                    TextField("39.90923", text: $store.latitude)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("经度")
                    TextField("116.397428", text: $store.longitude)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                }
                Toggle("输入为 GCJ-02（国内地图坐标）", isOn: $store.gcj02Input)
                    .font(.footnote)
            }
        } else if store.mode == .route {
            Section("航线速度") {
                HStack {
                    Text("速度")
                    Slider(value: $store.speedMps, in: 0.5...25, step: 0.5)
                    Text(String(format: "%.1f m/s", store.speedMps)).monospacedDigit()
                }
                Toggle("到终点后循环", isOn: $store.loopRoute)
            }
        }
    }

    @ViewBuilder
    private var joystickSection: some View {
        if store.mode == .joystick {
            Section {
                JoystickView(heading: $store.joystickHeading,
                             moving: $store.joystickMoving)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                HStack {
                    Text("方向")
                    Spacer()
                    Text("\(Int(store.joystickHeading))°").monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    Text("速度")
                    Slider(value: $store.joystickSpeedMps, in: 0.5...15, step: 0.5)
                    Text(String(format: "%.1f m/s", store.joystickSpeedMps)).monospacedDigit()
                }
                if let pos = store.joystickPosition {
                    Text(String(format: "当前位置 %.5f, %.5f", pos.latitude, pos.longitude))
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("起始点取当前真实定位；无定位时回退到定点表单坐标。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } header: {
                Text("摇杆")
            } footer: {
                Text("拖动摇杆 360° 移动，松手停止。方向 0°=北，顺时针；速度由滑杆控制。")
            }
        }
    }

    private var mapSection: some View {
        Section {
            Button {
                showMapPicker = true
            } label: {
                Label("地图选点 / 搜索地点", systemImage: "map.fill")
            }
            .disabled(isBusy)
        } footer: {
            Text("点按地图放置标记或按名称搜索，选定后回填定点表单；国内地图坐标默认按 GCJ-02 处理。")
        }
    }

    private var favoritesSection: some View {
        Section {
            ForEach(store.favorites, id: \.name) { fav in
                Button {
                    store.applyFavorite(fav)
                } label: {
                    HStack {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(Color.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fav.name).foregroundStyle(Color.primary)
                            Text("\(fav.latitude), \(fav.longitude)\(fav.gcj02 ? "（GCJ-02）" : "")")
                                .font(.caption2).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
            .onDelete { indexSet in
                for index in indexSet { store.removeFavorite(store.favorites[index]) }
            }
            Button {
                showFavoriteNameAlert = true
            } label: {
                Label("收藏当前坐标", systemImage: "star")
            }
            .disabled(store.mode != .fixed)
        } footer: {
            Text("点按条目应用并切到定点模式；左滑删除；收藏的是定点表单里当前的经纬度。")
        }
    }

    private var routeSection: some View {
        Section {
            Button {
                showGPXPicker = true
            } label: {
                Label("导入 GPX 航线", systemImage: "square.and.arrow.down")
            }
            .disabled(isBusy || store.mode != .route)
            Button {
                showRoutePlanner = true
            } label: {
                Label("地图道路路线规划", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .disabled(isBusy)
        } footer: {
            Text("GPX 航线用 trkpt/rtept 航点按直线段插值推进；道路路线经 MKDirections 沿真实道路生成，等速回放，可选循环。")
        }
    }

    private var settingsSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("NMEA 间隔")
                        Slider(value: $store.nmeaIntervalMs, in: 200...5000, step: 100)
                        Text("\(Int(store.nmeaIntervalMs))ms").monospacedDigit()
                    }
                    Toggle("微抖动（模拟 GPS 噪声）", isOn: $store.microJitter)
                    Toggle("抗回弹（持续补帧）", isOn: $store.antiSnapback)
                    Toggle("注入后自动浮窗指引", isOn: $store.refreshGuideEnabled)
                    Stepper("浮窗倒计时 \(Int(store.refreshGuideSeconds)) 秒", value: $store.refreshGuideSeconds, in: 3...30)
                }
                .padding(.vertical, 4)
            } label: {
                Label("高级设置", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    private var controlSection: some View {
        Section {
            if store.phase == .idle || store.isFailed {
                Button {
                    store.start()
                } label: {
                    Label("开始注入", systemImage: "location.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(NCTheme.accent)
            } else {
                Button {
                    store.stop()
                } label: {
                    Label("停止注入（恢复真实定位）", systemImage: "location.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                if store.phase == .linking || store.phase == .ready {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("iAP2 链路建立中（虚拟配件握手与 MFi 认证）…")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                guide.finish()
                PiPRefreshGuide.shared.begin(purpose: store.phase == .injecting ? .activate : .restore,
                                             autoSeconds: Int(store.refreshGuideSeconds))
            } label: {
                Label("浮窗指引刷新定位服务", systemImage: "pip.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(NCTheme.accent)
        } footer: {
            Text("浮窗指引 = 画中画小窗实时提示「关闭定位服务 → 自动倒计时 → 重新打开」，并尝试自动跳转系统定位页；用于注入后强制锁定坐标 / 停止后恢复真实 GPS（对齐 Reloc）。")
        }
    }

    private var logSection: some View {
        LogSection(header: "日志")
    }

    private var noteSection: some View {
        NCNoticeSection(title: "须知与风险", items: [
            "机制逆向自 Reloc（dev.reloc.ios）：通过私有框架 CoreAccessories 发布 socketpair 虚拟配件端点，跑完整 iAP2 链路 + MFi 证书认证，把注入坐标当作「硬件 GPS 配件」喂给 locationd，全系统应用可见。",
            "链路协议常量集中在 IAP2Const；如真机握手/认证在某固件上失败，按日志调整消息/参数 ID 即可。传输、链路、认证三段状态灯可逐步定位。",
            "注入期间 App 需保持活跃：后台定位 + 静音音频双保活；锁屏长时间注入请留意耗电。停止注入会自动请求一次真实定位刷新系统缓存。",
            "注入后建议用「浮窗指引刷新定位服务」：按小窗提示关闭定位服务 → 自动 7 秒倒计时清空系统定位缓存 → 重新打开，注入坐标即全系统生效（系统沿用缓存定位时，这是唯一可靠的强制切换方式）。",
            "虚拟定位可能违反部分应用的服务条款（打卡/游戏类），请自行评估风险；本项目 GPL-3.0 发布。"
        ])
    }

    private var isBusy: Bool {
        store.phase == .linking || store.phase == .ready || store.phase == .injecting
    }

    private var phaseText: String {
        switch store.phase {
        case .idle: return "未注入"
        case .linking: return "链路建立中"
        case .ready: return "定位流就绪"
        case .injecting: return "注入中"
        case .failed(let e): return "失败：\(e)"
        }
    }

    private var phaseTone: NCStatusTone {
        switch store.phase {
        case .injecting, .ready: return .ok
        case .linking: return .warn
        case .failed: return .bad
        default: return .idle
        }
    }

    private static func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

// MARK: - 摇杆（Reloc 融合）

/// 摇杆控件：拖动 360° 设置方向，松手归位停止。
/// 对应 Reloc 的 joystick（360° 推杆自由移动）。
private struct JoystickView: View {
    @Binding var heading: Double   // 0-360，0=北，顺时针
    @Binding var moving: Bool

    private let radius: CGFloat = 84
    private let knobSize: CGFloat = 60

    @State private var drag: CGSize = .zero

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(.secondarySystemBackground))
            Circle()
                .strokeBorder(Color.secondary.opacity(0.4),
                              style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            // 十字参考线
            Path { p in
                p.move(to: CGPoint(x: radius + 4, y: 4))
                p.addLine(to: CGPoint(x: radius + 4, y: radius * 2 + 4))
                p.move(to: CGPoint(x: 4, y: radius + 4))
                p.addLine(to: CGPoint(x: radius * 2 + 4, y: radius + 4))
            }
            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            Circle()
                .fill(Color.accentColor.opacity(0.85))
                .frame(width: knobSize, height: knobSize)
                .shadow(radius: 3)
                .offset(drag)
                .gesture(stickGesture)
        }
        .frame(width: radius * 2 + 8, height: radius * 2 + 8)
    }

    private var stickGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                var t = value.translation
                let mag = hypot(t.width, t.height)
                if mag > radius {
                    let s = radius / mag
                    t = CGSize(width: t.width * s, height: t.height * s)
                }
                drag = t
                let h = atan2(t.width, -t.height) * 180 / .pi
                heading = (h + 360).truncatingRemainder(dividingBy: 360)
                moving = true
            }
            .onEnded { _ in
                drag = .zero
                moving = false
            }
    }
}

// MARK: - 地图选点 / 地点搜索

/// 地图选点面板：点按地图放置标记、按名称搜索地点，选定后回填定点表单。
/// 对应 Reloc 的 LocationSearchCompleter（搜索）与 activeMapCoordinate（地图选点）。
struct LocationMapPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var latitude: String
    @Binding var longitude: String
    @Binding var gcj02Input: Bool
    /// 确认后的收尾动作（例如切到定点模式）。
    var onApply: () -> Void

    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 39.90923, longitude: 116.397428),
        span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05))
    @State private var picked: CLLocationCoordinate2D?
    @State private var searchText = ""
    @State private var results: [MKMapItem] = []
    @State private var isSearching = false
    @State private var searchError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchHeader
                if !results.isEmpty || searchError != nil {
                    resultList
                }
                MapTapPicker(region: $region, picked: $picked)
                footer
            }
            .navigationTitle("地图选点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用此点") { confirm() }
                        .disabled(picked == nil)
                }
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索地点（如 天安门）", text: $searchText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { search(searchText) }
            }
            .padding(8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(8)
            Button("搜索") { search(searchText) }
                .buttonStyle(.borderedProminent)
                .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let searchError {
                Text(searchError).font(.footnote).foregroundStyle(.orange)
                    .padding(.horizontal).padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results, id: \.self) { item in
                            Button { choose(item) } label: {
                                HStack {
                                    Image(systemName: "mappin.circle")
                                        .foregroundStyle(Color.orange)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.name ?? "未命名地点").foregroundStyle(Color.primary)
                                        if let addr = item.placemark.title {
                                            Text(addr).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal).padding(.vertical, 6)
                            }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
        }
        .background(Color(.systemBackground))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let picked {
                    Text(String(format: "已选：%.6f, %.6f", picked.latitude, picked.longitude))
                        .font(.footnote).monospacedDigit()
                } else {
                    Text("点按地图放置标记，或搜索地点").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Toggle("地图坐标为 GCJ-02（国内地图）", isOn: $gcj02Input)
                .font(.footnote)
            Text("国内 Apple 地图为高德数据（GCJ-02），注入时会自动转 WGS-84；境外地图请关闭此开关。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearching = true
        searchError = nil
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = q
        request.region = region
        MKLocalSearch(request: request).start { response, error in
            DispatchQueue.main.async {
                isSearching = false
                if let error {
                    searchError = error.localizedDescription
                    results = []
                } else if let items = response?.mapItems, !items.isEmpty {
                    results = items
                    // 地图聚焦到首个结果附近，但不自动选中，等用户点选列表
                    let first = items[0].placemark.coordinate
                    region = MKCoordinateRegion(center: first,
                                                span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05))
                } else {
                    searchError = "未找到「\(q)」"
                    results = []
                }
            }
        }
    }

    private func choose(_ item: MKMapItem) {
        let coord = item.placemark.coordinate
        picked = coord
        region = MKCoordinateRegion(center: coord,
                                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02))
        results = []
    }

    private func confirm() {
        guard let picked else { return }
        latitude = String(format: "%.6f", picked.latitude)
        longitude = String(format: "%.6f", picked.longitude)
        onApply()
        dismiss()
    }
}

/// 点按选点的 MKMapView 封装（iOS 16 无 MapReader，用 UIKit 手势转换坐标）。
private struct MapTapPicker: UIViewRepresentable {
    @Binding var region: MKCoordinateRegion
    @Binding var picked: CLLocationCoordinate2D?

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.setRegion(region, animated: false)
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.tapped(_:)))
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncAnnotation(map, picked: picked)
        // 仅当外部（搜索定位）改变了 region 时才移动地图，避免与用户拖拽打架
        if let last = context.coordinator.lastAppliedRegion {
            if !Self.regionsEqual(last, region) {
                map.setRegion(region, animated: true)
                context.coordinator.lastAppliedRegion = region
            }
        } else {
            context.coordinator.lastAppliedRegion = region
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private static func regionsEqual(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        abs(a.center.latitude - b.center.latitude) < 1e-6 &&
        abs(a.center.longitude - b.center.longitude) < 1e-6 &&
        abs(a.span.latitudeDelta - b.span.latitudeDelta) < 1e-6 &&
        abs(a.span.longitudeDelta - b.span.longitudeDelta) < 1e-6
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapTapPicker
        var lastAppliedRegion: MKCoordinateRegion?

        init(_ parent: MapTapPicker) { self.parent = parent }

        @objc func tapped(_ sender: UITapGestureRecognizer) {
            guard let map = sender.view as? MKMapView else { return }
            let point = sender.location(in: map)
            let coord = map.convert(point, toCoordinateFrom: map)
            parent.picked = coord
        }

        func syncAnnotation(_ map: MKMapView, picked: CLLocationCoordinate2D?) {
            map.removeAnnotations(map.annotations)
            guard let picked else { return }
            let annotation = MKPointAnnotation()
            annotation.coordinate = picked
            annotation.title = String(format: "%.5f, %.5f", picked.latitude, picked.longitude)
            map.addAnnotation(annotation)
        }
    }
}

// MARK: - 道路路线规划

/// 地图道路路线规划：选起点/终点 → MKDirections 生成驾车/步行路线 → 转航点回填航线。
/// 对应 Reloc 的 RoadRoutePlanner（MKDirections）。

/// 路线规划交通方式（Hashable，供 SwiftUI Picker 使用）。
private enum RouteTransport: CaseIterable, Hashable {
    case drive
    case walk

    var directionsType: MKDirectionsTransportType {
        switch self {
        case .drive: return .automobile
        case .walk: return .walking
        }
    }

    var routeName: String {
        switch self {
        case .drive: return "驾车路线"
        case .walk: return "步行路线"
        }
    }
}

struct RoutePlannerView: View {
    @Environment(\.dismiss) private var dismiss
    /// 确认后把航点交回调用方（回填到航线模式）。
    var onRoute: ([GPXWaypoint], String) -> Void

    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 39.90923, longitude: 116.397428),
        span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2))
    @State private var start: CLLocationCoordinate2D?
    @State private var end: CLLocationCoordinate2D?
    @State private var routePoints: [CLLocationCoordinate2D] = []
    @State private var transport: RouteTransport = .drive
    @State private var isPlanning = false
    @State private var errorText: String?
    @State private var distanceMeters: Double = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                transportBar
                RoutePlannerMap(region: $region, start: start, end: end,
                                routePoints: routePoints) { coord in
                    handleTap(coord)
                }
                footer
            }
            .navigationTitle("道路路线规划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用路线") { confirm() }
                        .disabled(routePoints.count < 2)
                }
            }
        }
    }

    private var transportBar: some View {
        Picker("方式", selection: $transport) {
            Text("驾车").tag(RouteTransport.drive)
            Text("步行").tag(RouteTransport.walk)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .onChange(of: transport) { _ in
            if start != nil && end != nil { plan() }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(statusText).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if distanceMeters > 0 {
                    Text(String(format: "%.1f km", distanceMeters / 1000)).font(.footnote).monospacedDigit()
                }
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Button("生成路线") { plan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(start == nil || end == nil || isPlanning)
                Button("清除") { reset() }
                    .disabled(start == nil && end == nil)
                Spacer()
            }
        }
        .padding(12)
    }

    private var statusText: String {
        if start == nil { return "点按地图设置起点" }
        if end == nil { return "点按地图设置终点" }
        return "已选起终点，点「生成路线」"
    }

    private func handleTap(_ coord: CLLocationCoordinate2D) {
        if start == nil { start = coord }
        else if end == nil { end = coord; plan() }
        else { start = coord; end = nil; routePoints = []; distanceMeters = 0; errorText = nil }
    }

    private func reset() {
        start = nil; end = nil; routePoints = []; distanceMeters = 0; errorText = nil
    }

    private func plan() {
        guard let start, let end else { return }
        isPlanning = true
        errorText = nil
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = transport.directionsType
        request.requestsAlternateRoutes = false
        MKDirections(request: request).calculate { response, error in
            DispatchQueue.main.async {
                isPlanning = false
                if let error {
                    errorText = "路线规划失败：\(error.localizedDescription)"
                    routePoints = []
                    distanceMeters = 0
                } else if let route = response?.routes.first {
                    let count = route.polyline.pointCount
                    var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: count)
                    route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
                    routePoints = coords
                    distanceMeters = route.distance
                } else {
                    errorText = "没有可用路线"
                    routePoints = []
                    distanceMeters = 0
                }
            }
        }
    }

    private func confirm() {
        let waypoints = routePoints.map { GPXWaypoint(lat: $0.latitude, lon: $0.longitude, elevation: nil) }
        let name = transport.routeName
        onRoute(waypoints, name)
        dismiss()
    }
}

/// 道路路线地图：显示起点/终点标记与路线折线，点按选点。
private struct RoutePlannerMap: UIViewRepresentable {
    @Binding var region: MKCoordinateRegion
    var start: CLLocationCoordinate2D?
    var end: CLLocationCoordinate2D?
    var routePoints: [CLLocationCoordinate2D]
    var onTap: (CLLocationCoordinate2D) -> Void

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.setRegion(region, animated: false)
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.tapped(_:)))
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.redraw(map)
        if let last = context.coordinator.lastAppliedRegion {
            if !Self.regionsEqual(last, region) {
                map.setRegion(region, animated: true)
                context.coordinator.lastAppliedRegion = region
            }
        } else {
            context.coordinator.lastAppliedRegion = region
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private static func regionsEqual(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        abs(a.center.latitude - b.center.latitude) < 1e-6 &&
        abs(a.center.longitude - b.center.longitude) < 1e-6 &&
        abs(a.span.latitudeDelta - b.span.latitudeDelta) < 1e-6 &&
        abs(a.span.longitudeDelta - b.span.longitudeDelta) < 1e-6
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: RoutePlannerMap
        var lastAppliedRegion: MKCoordinateRegion?

        init(_ parent: RoutePlannerMap) { self.parent = parent }

        @objc func tapped(_ sender: UITapGestureRecognizer) {
            guard let map = sender.view as? MKMapView else { return }
            let point = sender.location(in: map)
            parent.onTap(map.convert(point, toCoordinateFrom: map))
        }

        func redraw(_ map: MKMapView) {
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)
            if let start = parent.start {
                map.addAnnotation(annotation(start, "起点"))
            }
            if let end = parent.end {
                map.addAnnotation(annotation(end, "终点"))
            }
            if parent.routePoints.count > 1 {
                let polyline = parent.routePoints.withUnsafeBufferPointer {
                    MKPolyline(coordinates: $0.baseAddress!, count: $0.count)
                }
                map.addOverlay(polyline)
            }
        }

        private func annotation(_ coord: CLLocationCoordinate2D, _ title: String) -> MKPointAnnotation {
            let a = MKPointAnnotation()
            a.coordinate = coord
            a.title = title
            return a
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 4
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - 浮窗指引刷新定位服务（对齐 Reloc 的画中画刷新浮窗）

/// 画中画浮窗指引：关闭「定位服务」→ 自动倒计时清空系统定位缓存 → 重新打开。
/// 注入开始后用它强制系统锁定注入坐标（外设 GPS），停止后用它恢复真实 GPS。
/// 机制：AVSampleBufferDisplayLayer 手动供帧 + AVPictureInPictureController（无越狱合法 API），
/// 文案对齐 Reloc 的 pip.* 引导（step1 关定位 → 7s 倒计时 → step3 重开）。
final class PiPRefreshGuide: NSObject, ObservableObject {
    static let shared = PiPRefreshGuide()

    enum Purpose { case activate, restore }
    enum Step: Equatable {
        case idle, preparing, waitOff, countdown, waitOn, done
    }

    @Published private(set) var step: Step = .idle
    @Published private(set) var purpose: Purpose = .activate
    @Published private(set) var countdown: Int = 0
    @Published private(set) var floating = false
    @Published var autoSeconds = 7

    private var layer: AVSampleBufferDisplayLayer?
    private var pip: AVPictureInPictureController?
    private var host: UIView?
    private var poll: Timer?
    private var drawer: Timer?
    private var audioPlayer: AVAudioPlayer?
    private var countdownStart: Date?

    override private init() { super.init() }

    // MARK: 状态文案（页面展示）

    var headline: String {
        switch step {
        case .idle: return "未启动"
        case .preparing: return "准备刷新定位服务…"
        case .waitOff: return "① 关闭系统「定位服务」"
        case .countdown: return "② 正在清空系统定位缓存"
        case .waitOn: return "③ 请重新打开「定位服务」"
        case .done: return purpose == .restore ? "本机真实定位已恢复 ✓" : "定位服务已刷新 ✓"
        }
    }

    var subheadline: String {
        switch step {
        case .idle: return "点「浮窗指引刷新定位服务」开始"
        case .preparing: return "请按浮窗指引关闭再开启定位服务"
        case .waitOff: return "关闭后将自动开始 \(autoSeconds) 秒倒计时，无需手动计时"
        case .countdown: return "请保持「定位服务」关闭，等待倒计时结束"
        case .waitOn: return purpose == .restore ? "打开开关后将立即切回本机真实 GPS" : "打开开关后注入坐标将立即全系统生效"
        case .done: return "已清空缓存并重开定位服务，可切去任意 App 使用"
        }
    }

    var stepText: String {
        switch step {
        case .idle: return "未启动"
        case .preparing: return "准备中…"
        case .waitOff: return "等待关闭定位服务"
        case .countdown: return "\(countdown) 秒"
        case .waitOn: return "等待重新打开"
        case .done: return "完成"
        }
    }

    // MARK: 启动 / 停止

    func begin(purpose p: Purpose, autoSeconds s: Int? = nil) {
        if let s { autoSeconds = s }
        purpose = p
        stopTimers()
        step = .preparing
        countdown = 0
        LogStore.shared.append("[pip] 浮窗指引启动（\(p == .activate ? "注入生效" : "恢复真实定位")模式）")

        startAudioKeepAlive()
        setupPiP()
        openSystemPrefs()

        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollTick()
        }
        drawer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.drawCurrentFrame()
        }
        drawCurrentFrame()
    }

    /// 结束指引（浮窗关闭、计时停止）。
    func finish() {
        stopTimers()
        pip?.stopPictureInPicture()
        cleanup()
        step = .idle
        countdown = 0
        LogStore.shared.append("[pip] 浮窗指引结束")
    }

    private func stopTimers() {
        poll?.invalidate(); poll = nil
        drawer?.invalidate(); drawer = nil
    }

    private func cleanup() {
        pip = nil
        layer?.removeFromSuperlayer()
        layer = nil
        host?.removeFromSuperview()
        host = nil
        audioPlayer?.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        floating = false
    }

    // MARK: 状态机（0.5s 轮询定位服务开关）

    private func pollTick() {
        guard step != .idle, step != .done else { return }
        let enabled = CLLocationManager.locationServicesEnabled()
        switch step {
        case .preparing:
            if !enabled {
                step = .waitOff
            }
        case .waitOff:
            if !enabled {
                step = .countdown
                countdownStart = Date()
                countdown = autoSeconds
                LogStore.shared.append("[pip] 定位服务已关闭，开始 \(autoSeconds) 秒倒计时清缓存")
            }
        case .countdown:
            let remain = autoSeconds - Int(Date().timeIntervalSince(countdownStart ?? Date()))
            countdown = max(0, remain)
            if remain <= 0 {
                step = .waitOn
                LogStore.shared.append("[pip] 倒计时结束，请重新打开「定位服务」")
            }
        case .waitOn:
            if enabled {
                step = .done
                LogStore.shared.append(purpose == .activate
                    ? "[pip] 定位服务已重开，注入坐标应已全系统生效（外设 GPS）"
                    : "[pip] 定位服务已重开，本机真实 GPS 恢复中")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    if self?.step == .done { self?.finish() }
                }
            }
        default:
            break
        }
    }

    // MARK: PiP 搭建

    private func setupPiP() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            LogStore.shared.append("[pip] 设备不支持画中画浮窗，请按页面指引手动操作")
            return
        }
        let lv = AVSampleBufferDisplayLayer()
        lv.videoGravity = .resizeAspect
        // 不设置 controlTimebase（CMTimebase C API 在新 SDK 已移除）；
        // 供帧节奏由 enqueue + delegate 控制即可，PiP 内容正常显示。
        layer = lv

        let hv = UIView()
        hv.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        hv.alpha = 0.01
        hv.isUserInteractionEnabled = false
        lv.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        hv.layer.addSublayer(lv)
        if let win = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            win.addSubview(hv)
        }
        host = hv

        let src = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: lv, playbackDelegate: self)
        let ctrl = AVPictureInPictureController(contentSource: src)
        ctrl.canStartPictureInPictureAutomaticallyFromInline = false
        pip = ctrl
        ctrl.startPictureInPicture()
    }

    private func openSystemPrefs() {
        let schemes = ["App-Prefs:root=Privacy&path=LOCATION", "App-Prefs:LOCATION"]
        func tryOpen(_ idx: Int) {
            guard idx < schemes.count, let url = URL(string: schemes[idx]) else {
                LogStore.shared.append("[pip] 请手动打开：设置 → 隐私与安全性 → 定位服务")
                return
            }
            UIApplication.shared.open(url, options: [:]) { ok in
                if !ok { tryOpen(idx + 1) }
            }
        }
        tryOpen(0)
    }

    // MARK: 音频保活（PiP 常驻需要活跃音频会话）

    private func startAudioKeepAlive() {
        if audioPlayer != nil { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: Self.silentWAVURL())
            p.numberOfLoops = -1
            p.volume = 0.0001
            p.play()
            audioPlayer = p
        } catch {
            LogStore.shared.append("[pip] 音频保活失败（浮窗可能无法后台常驻）：\(error.localizedDescription)")
        }
    }

    private static func silentWAVURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nightcat-pip-silence.wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            let sampleRate = 8000
            var pcm = Data(capacity: sampleRate * 2)
            for _ in 0..<sampleRate { pcm.append(contentsOf: [0, 0]) }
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

    // MARK: 画帧

    private func drawCurrentFrame() {
        guard let layer else { return }
        let size = CGSize(width: 480, height: 360)
        let headline = self.headline
        let sub = self.subheadline
        let purpose = self.purpose
        let seconds = self.countdown
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.10, green: 0.10, blue: 0.15, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let accent = UIColor(red: 0.42, green: 0.40, blue: 0.98, alpha: 1)

            let header = NSAttributedString(string: "夜猫工具箱 · 定位刷新", attributes: [
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.55),
            ])
            header.draw(at: CGPoint(x: 30, y: 26))

            if step == .countdown {
                let big = NSAttributedString(string: "\(seconds)", attributes: [
                    .font: UIFont.systemFont(ofSize: 92, weight: .bold),
                    .foregroundColor: accent,
                ])
                let bs = big.size()
                big.draw(at: CGPoint(x: (size.width - bs.width) / 2, y: 96))
                let unit = NSAttributedString(string: "秒", attributes: [
                    .font: UIFont.systemFont(ofSize: 20, weight: .medium),
                    .foregroundColor: accent.withAlphaComponent(0.8),
                ])
                unit.draw(at: CGPoint(x: (size.width + bs.width) / 2 + 6, y: 150))
            } else if step == .done {
                let ok = NSAttributedString(string: purpose == .restore ? "✓ 已恢复" : "✓ 已生效", attributes: [
                    .font: UIFont.systemFont(ofSize: 64, weight: .bold),
                    .foregroundColor: UIColor.systemGreen,
                ])
                let os = ok.size()
                ok.draw(at: CGPoint(x: (size.width - os.width) / 2, y: 120))
            } else {
                let num = NSAttributedString(string: step == .waitOn ? "③" : "①", attributes: [
                    .font: UIFont.systemFont(ofSize: 72, weight: .bold),
                    .foregroundColor: accent,
                ])
                let ns = num.size()
                num.draw(at: CGPoint(x: (size.width - ns.width) / 2, y: 92))
            }

            let h = NSAttributedString(string: headline, attributes: [
                .font: UIFont.systemFont(ofSize: 26, weight: .semibold),
                .foregroundColor: UIColor.white,
            ])
            let hs = h.size()
            h.draw(at: CGPoint(x: (size.width - hs.width) / 2, y: 218))

            let s = NSAttributedString(string: sub, attributes: [
                .font: UIFont.systemFont(ofSize: 15),
                .foregroundColor: UIColor.white.withAlphaComponent(0.7),
            ])
            let ss = s.size()
            s.draw(at: CGPoint(x: (size.width - ss.width) / 2, y: 262))
        }
        guard let cg = img.cgImage, let sb = Self.sampleBuffer(from: cg) else { return }
        // 新 SDK 中 enqueue 声明为 throws；try? 在旧 SDK 仅产生无害警告
        try? layer.enqueue(sb)
        floating = pip?.isPictureInPictureActive ?? false
    }

    /// CGImage → CMSampleBuffer（BGRA pixel buffer）。
    private static func sampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        let w = image.width, h = image.height
        var pbOut: CVPixelBuffer?
        let attrs: CFDictionary = [
            kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue,
            kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue,
        ] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs, &pbOut) == kCVReturnSuccess,
              let pb = pbOut else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb),
                                  width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0))
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        UIGraphicsPushContext(ctx)
        UIImage(cgImage: image).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        UIGraphicsPopContext()

        var format: CMVideoFormatDescription?
        let bgraCodec: FourCharCode = 0x4247_5241  // 'BGRA'，对应 kCVPixelFormatType_32BGRA
        guard CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                             codecType: bgraCodec,
                                             width: Int32(w),
                                             height: Int32(h),
                                             extensions: nil,
                                             formatDescriptionOut: &format) == noErr,
              let fmt = format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 600),
            decodeTimeStamp: .invalid)
        var sampleOut: CMSampleBuffer?
        guard CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pb,
                                                 dataReady: true,
                                                 makeDataReadyCallback: nil,
                                                 refcon: nil,
                                                 formatDescription: fmt,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sampleOut) == noErr else { return nil }
        return sampleOut
    }
}

extension PiPRefreshGuide: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        // 常驻流式内容：播放范围取「无限」
        CMTimeRange(start: CMTime.zero, duration: CMTime.positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {
        // 供帧模式：无需 seek/pause 控制，保持默认即可
    }

    func pictureInPictureControllerTimeRangeDidEnd(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            self?.floating = false
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // PiP 窗口尺寸变化时重画一帧适配
        DispatchQueue.main.async { [weak self] in
            self?.drawCurrentFrame()
        }
    }

    var isPictureInPictureSuspendSupported: Bool { true }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            LogStore.shared.append("[pip] 画中画启动失败：\(error.localizedDescription)（仍可按页面指引手动操作）")
            self?.floating = false
        }
    }
}
