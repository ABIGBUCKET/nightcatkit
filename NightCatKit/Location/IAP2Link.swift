// SPDX-License-Identifier: GPL-3.0-only
//
//  IAP2Link.swift
//  iAP2 链路状态机（对应 Reloc 的 IAP2Link.swift）：
//  控制/数据会话协商（SYN→SYNACK→ACK）→ Identify → MFi 认证（挑战签名）
//  → 定位包发送（NMEA 帧）。
//
//  ⚠️ 字节级参数以 Apple 公开 iAP2 规范 + Reloc 二进制字符串交叉验证实现；
//  消息 ID / 参数 ID 全部集中在 IAP2Const，真机联调时只需调这一块。

import Foundation
import CoreLocation

// MARK: - 协议常量（联调调参区）

enum IAP2Const {
    // 消息 ID（iAP2 公开规范）
    static let msgIdentify: UInt16        = 0x0001
    static let msgVerifyAuth: UInt16      = 0x0005
    static let msgLocationPacket: UInt16  = 0x8000

    // Identify 参数 ID
    static let paramName: UInt16          = 0x000B
    static let paramModel: UInt16         = 0x000C
    static let paramManufacturer: UInt16  = 0x000D
    static let paramSerialNumber: UInt16  = 0x000E
    static let paramMaxPayload: UInt16    = 0x000F
    static let paramFirmwareVersion: UInt16 = 0x0010
    static let paramHardwareVersion: UInt16 = 0x0011
    static let paramProtocols: UInt16     = 0x0013

    // 认证参数 ID
    static let paramAuthCert: UInt16      = 0x000A
    static let paramAuthChallenge: UInt16 = 0x000B
    static let paramAuthResponse: UInt16  = 0x000C

    // 链路参数（SYN 携带）
    static let paramLinkVersion: UInt16   = 0x0000
    static let paramSupportedPayload: UInt16 = 0x0004

    static let accessoryName = "NightCat GPS"
    static let accessoryModel = "NC-GPS-1"
    static let accessoryManufacturer = "NightCat"
    static let controlSession: UInt8 = 0
    static let dataSession: UInt8 = 1
    static let maxPayload: UInt16 = 16384
}

// MARK: - 链路

/// iAP2 链路：持有虚拟传输、维护会话序号、收发与包分发。
final class IAP2Link {
    enum Phase: Equatable {
        case idle
        case connecting          // 发布虚拟配件
        case transportReady      // 传输就绪
        case handshaking         // SYN/SYNACK
        case linkUp              // 控制会话就绪
        case identifying         // Identify 已发送
        case authenticating      // 认证进行中
        case ready               // 定位流可用
        case failed(String)
    }

    private let queue = DispatchQueue(label: "com.nightcat.iap2.link", qos: .userInitiated)
    private var transport: NCVirtualTransport?
    private let buffer = NCIAP2MessageBuffer()
    private var onPhase: ((Phase) -> Void)?
    private var onMessage: ((UInt16, [NCIAP2Parameter], Data) -> Void)?
    private var signer: MFiSigner?
    private var seq: UInt16 = 0
    private var peerAck: UInt16 = 0

    private(set) var phase: Phase = .idle

    var statusText: String {
        switch phase {
        case .idle: return "未启动"
        case .connecting: return "发布虚拟配件…"
        case .transportReady: return "传输就绪"
        case .handshaking: return "链路握手…"
        case .linkUp: return "链路已建立"
        case .identifying: return "身份识别…"
        case .authenticating: return "MFi 认证…"
        case .ready: return "定位流就绪"
        case .failed(let e): return "失败：\(e)"
        }
    }

    private func setPhase(_ p: Phase) {
        phase = p
        onPhase?(p)
    }

    /// 启动链路（异步）。onMessage 在链路串行队列回调。
    func start(onPhase: @escaping (Phase) -> Void,
               onMessage: @escaping (UInt16, [NCIAP2Parameter], Data) -> Void) {
        self.onPhase = onPhase
        self.onMessage = onMessage
        queue.async { [weak self] in
            guard let self else { return }
            self.setPhase(.connecting)
            let signer = MFiSigner()
            do {
                try signer.loadCredentials()
            } catch {
                LogStore.shared.append("[iap2] MFi 凭据加载失败：\(error.localizedDescription)")
                self.setPhase(.failed(error.localizedDescription))
                return
            }
            self.signer = signer

            let eventHandler: NCVirtualEventHandler = { [weak self] event, detail, data in
                guard let self else { return }
                self.queue.async {
                    switch event {
                    case .connected:
                        self.setPhase(.transportReady)
                        self.handshake()
                    case .incoming:
                        if let data { self.ingest(data) }
                    case .endpointRemoved, .connectionRemoved:
                        self.setPhase(.failed("虚拟配件被系统移除\(detail.map { "：\($0)" } ?? "")"))
                    case .closed:
                        if case .ready = self.phase { return }
                        if case .failed = self.phase { return }
                        self.setPhase(.failed("传输已关闭"))
                    @unknown default:
                        break
                    }
                }
            }
            do {
                let transport = try NCVirtualTransport.createTransport(eventHandler: eventHandler)
                self.transport = transport
                LogStore.shared.append("[iap2] 虚拟配件已发布（connection=\(transport.connectionUUID?.prefix(8) ?? "?")）")
                self.startReadLoop()
            } catch {
                LogStore.shared.append("[iap2] \(error.localizedDescription)")
                self.setPhase(.failed("CoreAccessories 不可用：\(error.localizedDescription)"))
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            // 礼貌断链：先 RST 再关传输（对应 reloc 的 iap2_link_reset_sent）
            self.sendControl(IAP2Const.controlSession, control: NCIAP2ControlRST, seq: self.seq, ack: 0, payload: Data())
            self.transport?.close()
            self.transport = nil
            self.setPhase(.idle)
            LogStore.shared.append("[iap2] 链路已关闭（RST 已发送）")
        }
    }

    // MARK: 发送原语

    private func packet(_ session: UInt8, _ control: UInt8, seq: UInt16, ack: UInt16, payload: Data) -> NCIAP2Packet {
        let p = NCIAP2Packet()
        p.session = session
        p.control = control
        p.sequence = seq
        p.acknowledgement = ack
        p.payload = payload
        return p
    }

    private func sendControl(_ session: UInt8, control: UInt8, seq: UInt16, ack: UInt16, payload: Data) {
        let frame = NCIAP2Wire.encodePacket(packet(session, control, seq: seq, ack: ack, payload: payload))
        rawSend(frame)
    }

    /// 发送一条消息（封装进数据会话包）。
    func sendMessage(_ message: NCIAP2Message, session: UInt8 = IAP2Const.dataSession) {
        seq &+= 1
        sendControl(session, control: NCIAP2ControlData, seq: seq, ack: peerAck, payload: message.encoded())
    }

    private func rawSend(_ data: Data) {
        guard let transport else { return }
        do {
            try transport.forwardData(data)
        } catch {
            LogStore.shared.append("[iap2] 发送失败：\(error.localizedDescription)")
        }
    }

    /// 参数 TLV 数组 → 原始字节（控制包载荷用）。
    private func encodedParameters(_ params: [NCIAP2Parameter]) -> Data {
        var body = Data()
        for p in params {
            var idLE = [UInt8](repeating: 0, count: 2)
            idLE[0] = UInt8(p.identifier & 0xFF)
            idLE[1] = UInt8((p.identifier >> 8) & 0xFF)
            var lenLE = [UInt8](repeating: 0, count: 2)
            let count = p.data.count
            lenLE[0] = UInt8(count & 0xFF)
            lenLE[1] = UInt8((count >> 8) & 0xFF)
            body.append(contentsOf: idLE)
            body.append(contentsOf: lenLE)
            body.append(p.data)
        }
        return body
    }

    // MARK: 握手 / Identify / 认证

    private func handshake() {
        setPhase(.handshaking)
        // 控制 SYN + 链路参数（版本 + 最大载荷）
        let params: [NCIAP2Parameter] = [
            NCIAP2Parameter(identifier: IAP2Const.paramLinkVersion, value: 1),
            NCIAP2Parameter(identifier: IAP2Const.paramSupportedPayload, value: IAP2Const.maxPayload),
        ]
        sendControl(IAP2Const.controlSession, control: NCIAP2ControlSYN, seq: 0, ack: 0,
                    payload: encodedParameters(params))
        LogStore.shared.append("[iap2] 控制 SYN 已发送")
    }

    private func sendIdentify() {
        setPhase(.identifying)
        let params: [NCIAP2Parameter] = [
            NCIAP2Parameter(identifier: IAP2Const.paramName, string: IAP2Const.accessoryName),
            NCIAP2Parameter(identifier: IAP2Const.paramModel, string: IAP2Const.accessoryModel),
            NCIAP2Parameter(identifier: IAP2Const.paramManufacturer, string: IAP2Const.accessoryManufacturer),
            NCIAP2Parameter(identifier: IAP2Const.paramSerialNumber, string: UUID().uuidString.prefix(8).uppercased()),
            NCIAP2Parameter(identifier: IAP2Const.paramMaxPayload, value: IAP2Const.maxPayload),
            NCIAP2Parameter(identifier: IAP2Const.paramFirmwareVersion, string: "1.0"),
            NCIAP2Parameter(identifier: IAP2Const.paramHardwareVersion, string: "1.0"),
            NCIAP2Parameter(identifier: IAP2Const.paramProtocols, string: "com.apple.coreaccessories.location"),
        ]
        sendMessage(NCIAP2Message(identifier: IAP2Const.msgIdentify, parameters: params), session: IAP2Const.controlSession)
        LogStore.shared.append("[iap2] Identify 已发送（\(IAP2Const.accessoryName)）")
    }

    private func respondToAuth(_ challenge: Data) {
        setPhase(.authenticating)
        guard let signer else {
            setPhase(.failed("签名器未就绪"))
            return
        }
        do {
            let response = try signer.signChallenge(challenge)
            let params: [NCIAP2Parameter] = [
                NCIAP2Parameter(identifier: IAP2Const.paramAuthCert, data: signer.certificateData),
                NCIAP2Parameter(identifier: IAP2Const.paramAuthResponse, data: response),
            ]
            sendMessage(NCIAP2Message(identifier: IAP2Const.msgVerifyAuth, parameters: params),
                        session: IAP2Const.controlSession)
            LogStore.shared.append("[iap2] 认证响应已发送（挑战 \(challenge.count)B → 签名 \(response.count)B）")
        } catch {
            setPhase(.failed("签名失败：\(error.localizedDescription)"))
        }
    }

    /// 发送一轮定位（NMEA 帧 → 定位包消息）。
    func sendLocationFrame(_ frame: Data) {
        guard case .ready = phase else { return }
        sendMessage(NCIAP2Message(identifier: IAP2Const.msgLocationPacket, rawBody: frame))
    }

    // MARK: 接收

    /// 独立线程读取 iPhone → 配件方向的数据流（socketpair 本端）。
    private func startReadLoop() {
        guard let sock = transport?.socket else { return }
        let thread = Thread { [weak self] in
            guard let self else { return }
            while self.phase != .idle, !sock.isClosed() {
                var timedOut = false
                // 流语义读：有多少读多少（readExactLength 会把短包卡到凑满为止）
                let data: Data?
                do {
                    data = try sock.readAvailableMaxLength(16384, timeout: 2.0, timedOut: &timedOut)
                } catch {
                    data = nil
                }
                if let data, !data.isEmpty {
                    self.queue.async { self.ingest(data) }
                } else if !timedOut {
                    // 对端关闭或错误：区分是否还在会话中
                    if self.phase != .idle {
                        self.queue.async {
                            if case .ready = self.phase { return }
                            if case .failed = self.phase { return }
                            self.setPhase(.failed("配件侧数据流中断"))
                        }
                        break
                    }
                }
            }
        }
        thread.name = "nightcat.iap2.read"
        thread.start()
    }

    private func ingest(_ data: Data) {
        buffer.append(data)
        for p in buffer.drainPackets() {
            switch p.control {
            case NCIAP2ControlSYNACK:
                // 控制 SYNACK：回 ACK，随后发 Identify
                if p.session == IAP2Const.controlSession {
                    peerAck = p.sequence
                    sendControl(IAP2Const.controlSession, control: NCIAP2ControlACK, seq: seq, ack: p.sequence, payload: Data())
                    setPhase(.linkUp)
                    sendIdentify()
                }
            case NCIAP2ControlSYN:
                if p.session == IAP2Const.controlSession {
                    sendControl(IAP2Const.controlSession, control: NCIAP2ControlSYNACK, seq: 0, ack: p.sequence, payload: Data())
                }
            case NCIAP2ControlACK:
                peerAck = p.acknowledgement
            case NCIAP2ControlRST:
                setPhase(.failed("对端重置了 iAP2 链路（RST）"))
            case NCIAP2ControlData:
                // 数据会话包：消息解析
                let body = p.payload
                guard body.count >= 2 else { break }
                let id = (UInt16(body[body.startIndex]) | (UInt16(body[body.startIndex + 1]) << 8))
                let params = NCIAP2Wire.parseParameters(body: body, fromOffset: 2)
                dispatchMessage(id: id, params: params, body: body)
            default:
                break
            }
        }
    }

    private func dispatchMessage(id: UInt16, params: [NCIAP2Parameter], body: Data) {
        switch id {
        case IAP2Const.msgVerifyAuth:
            // 收到认证挑战 → 签名回应（挑战可能走参数或消息体尾部）
            if let challenge = params.first(where: { $0.identifier == IAP2Const.paramAuthChallenge })?.data {
                respondToAuth(challenge)
            } else if body.count >= 16 {
                respondToAuth(body.suffix(16))
            } else {
                setPhase(.failed("认证消息缺挑战参数"))
            }
        case IAP2Const.msgIdentify:
            sendIdentify()
        default:
            // IdentifyAck / 认证结果等：推进阶段
            if case .identifying = phase { setPhase(.authenticating) }
            if case .authenticating = phase {
                setPhase(.ready)
                LogStore.shared.append("[iap2] 认证完成，定位流就绪")
            }
            onMessage?(id, params, body)
        }
    }
}
