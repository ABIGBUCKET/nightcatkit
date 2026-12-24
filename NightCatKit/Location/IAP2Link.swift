// SPDX-License-Identifier: GPL-3.0-only
//
//  IAP2Link.swift
//  1:1 精确移植 Reloc 的 IAP2 链路（帧格式 / 握手 / 会话状态机 / 收发语义）。
//
//  帧格式（与 Reloc RLIAP2Packet 完全一致）：
//    0..1  FF 5A
//    2..3  length 大端16 = 9 + payload.count + (payload.count>0 ? 1 : 0)
//    4     flags
//    5     sequence (UInt8)
//    6     acknowledgement (UInt8)
//    7     session (UInt8)
//    8     header checksum = 0 - sum(bytes[0..8])
//    9..   payload + (payload.count>0 ? payload checksum : 无)

import Foundation
import CoreLocation

enum NCIAP2Error: Error, LocalizedError {
    case link(String)
    case reset
    var errorDescription: String? {
        switch self {
        case .link(let s): return s
        case .reset: return "Peer reset the iAP2 link (RST)"
        }
    }
}

struct RLIAP2Packet {
    var flags: UInt8 = 0
    var sequence: UInt8 = 0
    var acknowledgement: UInt8 = 0
    var session: UInt8 = 0
    var payload: Data = Data()

    static let syn: UInt8 = 0x80
    static let ack: UInt8 = 0x40
    static let rst: UInt8 = 0x10

    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        var sum: UInt8 = 0
        for b in bytes { sum &+= b }
        return 0 &- sum
    }

    func encode() -> Data {
        var out = Data([0xFF, 0x5A])
        let length = UInt16(9 + payload.count + (payload.isEmpty ? 0 : 1))
        out.append(UInt8((length >> 8) & 0xFF))
        out.append(UInt8(length & 0xFF))
        out.append(flags)
        out.append(sequence)
        out.append(acknowledgement)
        out.append(session)
        let head = [UInt8](out)
        out.append(RLIAP2Packet.checksum(Array(head[0..<8])))
        if !payload.isEmpty {
            out.append(payload)
            out.append(RLIAP2Packet.checksum([UInt8](payload)))
        }
        return out
    }

    /// 9 字节头校验；返回总长度。data 至少 9 字节。
    static func validateHeaderData(_ data: Data) throws -> Int {
        guard data.count >= 9 else { throw NCIAP2Error.link("Truncated link header") }
        let b = [UInt8](data.prefix(9))
        guard b[0] == 0xFF && b[1] == 0x5A else { throw NCIAP2Error.link("Bad link marker") }
        let length = (Int(b[2]) << 8) | Int(b[3])
        guard length >= 9 && length <= 0x1000 else { throw NCIAP2Error.link("Malformed or oversized incoming iAP2 packet header") }
        guard checksum(Array(b[0..<8])) == b[8] else { throw NCIAP2Error.link("Bad link header checksum") }
        return length
    }

    static func decodeFromData(_ data: Data) throws -> RLIAP2Packet {
        let length = try validateHeaderData(data)
        guard data.count == length else { throw NCIAP2Error.link("Bad link length") }
        let bytes = [UInt8](data)
        // length == 9：空 payload（ACK/RST，无 payload 校验和）
        var payload = Data()
        if length > 9 {
            guard length >= 11 else { throw NCIAP2Error.link("Bad link length") }
            payload = Data(bytes[9..<(length - 1)])
            // 校验和只对 payload 本身求和（不含校验和字节）：0 - sum(payload) == 末字节
            guard checksum(Array(bytes[9..<(length - 1)])) == bytes[length - 1] else { throw NCIAP2Error.link("Bad link payload or checksum") }
        }
        return RLIAP2Packet(flags: bytes[4], sequence: bytes[5], acknowledgement: bytes[6],
                            session: bytes[7], payload: payload)
    }
}

struct RLIAP2Parameter {
    var id: UInt16
    var data: Data

    static func encode(id: UInt16, data: Data) -> Data {
        var out = Data()
        let len = UInt16(4 + data.count)
        out.append(UInt8((len >> 8) & 0xFF)); out.append(UInt8(len & 0xFF))
        out.append(UInt8((id >> 8) & 0xFF)); out.append(UInt8(id & 0xFF))
        out.append(data)
        return out
    }

    static func encodeText(id: UInt16, text: String) throws -> Data {
        guard !text.utf8.contains(0) else { throw NCIAP2Error.link("Embedded NUL in protocol string") }
        var v = Data(text.utf8)
        v.append(0)
        return encode(id: id, data: v)
    }

    static func parse(from body: Data) throws -> [RLIAP2Parameter] {
        var out: [RLIAP2Parameter] = []
        let bytes = [UInt8](body)
        var i = 0
        while i + 4 <= bytes.count {
            let len = (Int(bytes[i]) << 8) | Int(bytes[i+1])
            let id = (UInt16(bytes[i+2]) << 8) | UInt16(bytes[i+3])
            guard len >= 4 && i + len <= bytes.count else { throw NCIAP2Error.link("Invalid iAP2 parameter length") }
            out.append(RLIAP2Parameter(id: id, data: Data(bytes[(i+4)..<(i+len)])))
            i += len
        }
        if i != bytes.count && !bytes.isEmpty { throw NCIAP2Error.link("Truncated iAP2 parameter header") }
        return out
    }
}

struct RLIAP2Message {
    var id: UInt16
    var body: Data

    func encode() -> Data {
        var out = Data([0x40, 0x40])
        let length = UInt16(6 + body.count)
        out.append(UInt8((length >> 8) & 0xFF)); out.append(UInt8(length & 0xFF))
        out.append(UInt8((id >> 8) & 0xFF)); out.append(UInt8(id & 0xFF))
        out.append(body)
        return out
    }

    static func decode(from data: Data) throws -> RLIAP2Message {
        let bytes = [UInt8](data)
        guard bytes.count >= 6, bytes[0] == 0x40, bytes[1] == 0x40 else {
            throw NCIAP2Error.link("Invalid iAP2 control message header")
        }
        let length = (Int(bytes[2]) << 8) | Int(bytes[3])
        let id = (UInt16(bytes[4]) << 8) | UInt16(bytes[5])
        guard length >= 6 && bytes.count >= length else { throw NCIAP2Error.link("Invalid iAP2 control message header") }
        return RLIAP2Message(id: id, body: Data(bytes[6..<length]))
    }
}

/// 一条设备→配件消息（链路层接受后回传给会话层）。
struct NCIncomingMessage {
    let id: UInt16
    let parameters: [RLIAP2Parameter]
    let body: Data
}

final class IAP2Link {
    enum Phase: Equatable {
        case idle, connecting, transportReady, handshaking, linkUp, identifying, authenticating, ready, failed(String)
    }

    private let socketQueue = DispatchQueue(label: "com.nightcat.iap2.socket")
    private var transport: NCVirtualTransport?
    private var socket: NCStreamSocket?
    private var signer: MFiSigner?

    private(set) var phase: Phase = .idle
    private var onPhase: ((Phase) -> Void)?
    private var onMessage: ((UInt16, [RLIAP2Parameter], Data) -> Void)?

    // Reloc 状态
    private var sequence: UInt8 = UInt8.random(in: 0...255)
    private var peerSequence: UInt8 = 0
    private var controlSession: UInt8 = 1
    private var maximumPacket: Int = 4096
    private var retransmitSeconds: Double = 2.0
    private var messageQueue: [NCIncomingMessage] = []
    private var pendingCommands: [() throws -> Void] = []
    private var rxBuffer = Data()
    private var running = false
    private var sessionThread: Thread?
    private let stateLock = NSLock()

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

    func start(onPhase: @escaping (Phase) -> Void,
               onMessage: @escaping (UInt16, [RLIAP2Parameter], Data) -> Void) {
        guard !running else { return }
        self.onPhase = onPhase
        self.onMessage = onMessage
        running = true
        setPhase(.connecting)
        let t = Thread { [weak self] in
            self?.sessionLoop()
        }
        t.name = "nightcat.iap2.session"
        sessionThread = t
        t.start()
    }

    func stop() {
        running = false
        stateLock.lock()
        if let s = socket { s.nudge() }
        stateLock.unlock()
        sessionThread?.cancel()
        sessionThread = nil
        setPhase(.idle)
    }

    /// 发送一轮 NMEA（可为多句，按 \r\n 拆分成独立 text 参数）。
    func sendLocationFrame(_ frame: Data) {
        let text = String(decoding: frame, as: UTF8.self)
        let sentences = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        guard !sentences.isEmpty else { return }
        enqueue {
            var body = Data()
            for s in sentences {
                body += try RLIAP2Parameter.encodeText(id: 0, text: s)
            }
            try self.send(RLIAP2Message(id: 0xFFFB, body: body))
        }
    }

    // MARK: - 会话线程

    private func enqueue(_ block: @escaping () throws -> Void) {
        stateLock.lock()
        pendingCommands.append(block)
        stateLock.unlock()
    }

    private func popCommands() -> [() throws -> Void] {
        stateLock.lock()
        let cmds = pendingCommands
        pendingCommands.removeAll()
        stateLock.unlock()
        return cmds
    }

    private func popMessage() -> NCIncomingMessage? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !messageQueue.isEmpty else { return nil }
        return messageQueue.removeFirst()
    }

    private func sessionLoop() {
        do {
            let signer = MFiSigner()
            try signer.loadCredentials()
            self.signer = signer
            setPhase(.transportReady)
            let transport = try NCVirtualTransport.createTransport { [weak self] event, detail, data in
                guard let self else { return }
                switch event {
                case .connected:
                    LogStore.shared.append("[iap2] 虚拟配件已发布（\(detail ?? "?")）")
                case .endpointRemoved, .connectionRemoved:
                    self.setPhase(.failed("虚拟配件被系统移除\(detail.map { "：\($0)" } ?? "")"))
                case .closed:
                    if case .failed = self.phase { return }
                    if case .idle = self.phase { return }
                    self.setPhase(.failed("传输已关闭"))
                default: break
                }
            }
            self.transport = transport
            self.socket = transport.socket
            setPhase(.handshaking)
            try handshake()
            setPhase(.linkUp)
            while running, let sock = socket, !sock.isClosed() {
                for cmd in popCommands() {
                    do { try cmd() } catch { throw error }
                }
                if let msg = try receive(timeout: 0.2) {
                    dispatch(msg)
                }
            }
        } catch NCIAP2Error.reset {
            setPhase(.failed("对端重置了 iAP2 链路（RST）"))
        } catch {
            setPhase(.failed(error.localizedDescription))
        }
    }

    private func dispatch(_ msg: NCIncomingMessage) {
        switch msg.id {
        case 0xAA00:
            guard let signer, !signer.certificateContainerData.isEmpty else {
                setPhase(.failed("证书容器未就绪"))
                return
            }
            let body = RLIAP2Parameter.encode(id: 0, data: signer.certificateContainerData)
            try? send(RLIAP2Message(id: 0xAA01, body: body))
        case 0xAA02:
            guard let signer else { return }
            let filtered = msg.parameters.filter { $0.id == 0 }
            guard filtered.count == 1 else {
                setPhase(.failed("认证挑战参数数量异常"))
                return
            }
            do {
                let sig = try signer.signChallenge(filtered[0].data)
                let body = RLIAP2Parameter.encode(id: 0, data: sig)
                try send(RLIAP2Message(id: 0xAA03, body: body))
            } catch {
                setPhase(.failed("签名失败：\(error.localizedDescription)"))
            }
        case 0x1D00:
            do { try send(identificationMessage()) } catch {
                setPhase(.failed("发送 Identify 失败：\(error.localizedDescription)"))
            }
        case 0x1D02:
            setPhase(.ready)
            onMessage?(msg.id, msg.parameters, msg.body)
        case 0xAA05:
            setPhase(.ready)
            onMessage?(msg.id, msg.parameters, msg.body)
        default:
            onMessage?(msg.id, msg.parameters, msg.body)
        }
    }

    private func identificationMessage() throws -> RLIAP2Message {
        var body = Data()
        func textParam(_ id: UInt16, _ s: String) throws { body += try RLIAP2Parameter.encodeText(id: id, text: s) }
        try textParam(0, "Accessory Location Lab")
        try textParam(1, "AL-1")
        try textParam(2, "Local Research")
        try textParam(3, "AL-LOCAL-001")
        try textParam(4, "0.1")
        try textParam(5, "1")
        body += RLIAP2Parameter.encode(id: 6, data: Data([0xFF, 0xFB]))
        body += RLIAP2Parameter.encode(id: 7, data: Data([0xFF, 0xFA, 0xFF, 0xFC]))
        body += RLIAP2Parameter.encode(id: 8, data: Data([0x00]))
        body += RLIAP2Parameter.encode(id: 9, data: Data([0x00, 0x00]))
        try textParam(12, "en")
        try textParam(13, "en")
        var nested16 = Data()
        nested16 += RLIAP2Parameter.encode(id: 0, data: Data())
        nested16 += try RLIAP2Parameter.encodeText(id: 1, text: "Location Transport")
        nested16 += RLIAP2Parameter.encode(id: 2, data: Data())
        body += RLIAP2Parameter.encode(id: 0x10, data: nested16)
        var nested22 = Data()
        nested22 += RLIAP2Parameter.encode(id: 0, data: Data())
        nested22 += try RLIAP2Parameter.encodeText(id: 1, text: "GPS")
        nested22 += RLIAP2Parameter.encode(id: 0x11, data: Data())
        nested22 += RLIAP2Parameter.encode(id: 0x12, data: Data())
        body += RLIAP2Parameter.encode(id: 0x16, data: nested22)
        return RLIAP2Message(id: 0x1D01, body: body)
    }

    // MARK: - 链路收发

    private func writePacket(_ packet: RLIAP2Packet, timeout: Double?) throws {
        guard let sock = socket else { throw NCIAP2Error.link("socket closed") }
        // ObjC writeData:timeout:error: 导入为 write(_:timeout:) throws（BOOL+error 约定 → Void）
        try sock.write(packet.encode(), timeout: timeout ?? min(retransmitSeconds, 2.0))
    }

    private func readPacket(timeout: Double) throws -> RLIAP2Packet? {
        guard let sock = socket, !sock.isClosed() else { return nil }
        var timedOut = false
        var data = Data()
        // nullable 返回 + NSError** → 导入为 throws -> Data（nil 返回即抛出，timedOut 区分超时）
        do {
            data = try sock.readExactLength(9, timeout: timeout, timedOut: &timedOut)
        } catch {
            if timedOut { return nil }
            throw NCIAP2Error.link((error as NSError).localizedDescription)
        }
        let length = try RLIAP2Packet.validateHeaderData(data)
        if length > 9 {
            do {
                let rest = try sock.readExactLength(UInt(length - 9), timeout: min(timeout, 0.2), timedOut: &timedOut)
                data.append(rest)
            } catch {
                if timedOut { throw NCIAP2Error.link("Truncated link payload") }
                throw NCIAP2Error.link((error as NSError).localizedDescription)
            }
        }
        return try RLIAP2Packet.decodeFromData(data)
    }

    private func handshake() throws {
        // Reloc 的 SYN payload 固定 13 字节
        let payload = Data([0x01, 0x01, 0x10, 0x00, 0x07, 0xD0, 0x00, 0x16, 0x05, 0x01, 0x01, 0x00, 0x02])
        let syn = RLIAP2Packet(flags: RLIAP2Packet.syn, sequence: sequence,
                               acknowledgement: 0, session: 0, payload: payload)
        var lastErr: Error?
        for _ in 0..<3 {
            do { try writePacket(syn, timeout: min(retransmitSeconds, 2.0)) } catch { throw error }
            let deadline = Date().addingTimeInterval(min(retransmitSeconds, 2.0))
            while Date() < deadline {
                guard let pkt = try readPacket(timeout: 0.2) else { continue }
                if pkt.flags & RLIAP2Packet.rst != 0 { throw NCIAP2Error.reset }
                guard pkt.flags >= 0xC0 else { continue }
                guard pkt.acknowledgement == sequence else { continue }
                let p = [UInt8](pkt.payload)
                // Reloc 精确校验：payload.count > 12，p0==1，p1!=0，BE16(p[2..3])>=0xb
                guard p.count > 12, p[0] == 1, p[1] != 0,
                      (Int(p[2]) << 8) | Int(p[3]) >= 0xb else {
                    throw NCIAP2Error.link("Invalid handshake acknowledgement or parameters")
                }
                let tail = Array(p.dropFirst(10))
                guard tail.count % 3 == 0 else { throw NCIAP2Error.link("Unsupported peer iAP2 link parameters") }
                var accepted = false
                var i = 0
                while i + 3 <= tail.count {
                    if tail[i] == 1 && tail[i+1] == 0 && tail[i+2] == 2 { accepted = true; break }
                    i += 3
                }
                guard accepted else { throw NCIAP2Error.link("Peer did not accept control session (1, 0, 2)") }
                let peerMax = (Int(p[2]) << 8) | Int(p[3])
                let peerRetrans = Double((Int(p[4]) << 8) | Int(p[5])) / 1000.0
                maximumPacket = min(peerMax, 4096)
                retransmitSeconds = max(peerRetrans, 0.1)
                peerSequence = pkt.sequence
                let ackPacket = RLIAP2Packet(flags: RLIAP2Packet.ack, sequence: sequence,
                                             acknowledgement: peerSequence, session: 0, payload: Data())
                try writePacket(ackPacket, timeout: min(retransmitSeconds, 2.0))
                LogStore.shared.append("[iap2] 握手完成（maxPacket=\(maximumPacket)，retransmit=\(retransmitSeconds)s）")
                return
            }
            lastErr = NCIAP2Error.link("No iAP2 SYN acknowledgement from device")
        }
        throw lastErr ?? NCIAP2Error.link("No iAP2 SYN acknowledgement from device")
    }

    /// Reloc accept 的精确语义（0x100062600）：
    /// RST→抛错；SYN→seq==peerSequence 则回 ACK（ack=SYN 的 seq），否则抛错；
    /// 空 payload 或 0x20 位→直接 return（**不回 ACK**，避免 ACK 乒乓）；
    /// payload 非空且 seq==peerSequence+1→推进 peerSequence，session==1 时喂缓冲抽出消息；
    /// 最后统一回 ACK（flags=0x40, sequence=本地seq, acknowledgement=peerSequence, session=0）。
    private func accept(_ packet: RLIAP2Packet) throws {
        if packet.flags & RLIAP2Packet.rst != 0 { throw NCIAP2Error.reset }
        if packet.flags & RLIAP2Packet.syn != 0 {
            guard packet.sequence == peerSequence else {
                throw NCIAP2Error.link("Unexpected new SYN during established link")
            }
            let ackPacket = RLIAP2Packet(flags: RLIAP2Packet.ack, sequence: sequence,
                                         acknowledgement: packet.sequence, session: 0, payload: Data())
            try writePacket(ackPacket, timeout: min(retransmitSeconds, 2.0))
            return
        }
        if packet.payload.isEmpty || packet.flags & 0x20 != 0 { return }
        if packet.sequence == peerSequence &+ 1 {
            peerSequence = packet.sequence
            if packet.session == 1 {
                try queueMessages(from: packet.payload)
            }
        }
        let ackPacket = RLIAP2Packet(flags: RLIAP2Packet.ack, sequence: sequence,
                                     acknowledgement: peerSequence, session: 0, payload: Data())
        try writePacket(ackPacket, timeout: min(retransmitSeconds, 2.0))
    }

    /// 对应 Reloc 的 RLIAP2MessageBuffer.feedData + drainPackets：
    /// 按 40 40 消息头里的 length 字段增量重组（跨包消息），无效头清空缓冲。
    private func queueMessages(from chunk: Data) throws {
        rxBuffer.append(chunk)
        while rxBuffer.count > 5 {
            let bytes = [UInt8](rxBuffer)
            guard bytes[0] == 0x40, bytes[1] == 0x40 else { rxBuffer.removeAll(); return }
            let msgLen = (Int(bytes[2]) << 8) | Int(bytes[3])
            guard msgLen > 5 else { rxBuffer.removeAll(); return }
            guard rxBuffer.count >= msgLen else { return }   // 半包，等下一个数据包
            let body = Data(bytes[6..<msgLen])
            let id = (UInt16(bytes[4]) << 8) | UInt16(bytes[5])
            let params = (try? RLIAP2Parameter.parse(from: body)) ?? []
            stateLock.lock()
            messageQueue.append(NCIncomingMessage(id: id, parameters: params, body: body))
            stateLock.unlock()
            rxBuffer = Data(bytes[msgLen...])
        }
    }

    /// Reloc send 的精确语义（0x100061310）：
    /// encoded.count<=5 直接返回；分片大小 = max(maximumPacket-10, 1)；
    /// 每片：本地 sequence++ 存回 → 发包（0x40, seq, ack=peerSequence, session=1, chunk）；
    /// 等待 ACK（deadline = 2.0s）：读包 → accept → 检查 ACK 位且 ack==本地最新 seq；
    /// 超时则**重发同一片**（offset 不变、sequence 再 ++，无重试上限）；
    /// 靠读错误 / RST / 停止标志退出。
    private func send(_ message: RLIAP2Message) throws {
        let encoded = message.encode()
        guard encoded.count > 5 else { return }
        let chunkSize = max(1, maximumPacket - 10)
        let waitSeconds = min(max(retransmitSeconds, 0.1), 2.0)
        var offset = 0
        while offset < encoded.count {
            let end = min(offset + chunkSize, encoded.count)
            let chunk = encoded.subdata(in: encoded.startIndex + offset..<encoded.startIndex + end)
            sequence = sequence &+ 1
            let packet = RLIAP2Packet(flags: RLIAP2Packet.ack, sequence: sequence,
                                      acknowledgement: peerSequence, session: 1, payload: chunk)
            try writePacket(packet, timeout: min(retransmitSeconds, 2.0))
            let deadline = Date().addingTimeInterval(waitSeconds)
            var acked = false
            while Date() < deadline {
                if !running { throw NCIAP2Error.link("cancelled") }
                if let pkt = try readPacket(timeout: 0.2) {
                    try accept(pkt)
                    if pkt.flags & RLIAP2Packet.ack != 0 && pkt.acknowledgement == sequence {
                        acked = true
                        break
                    }
                }
            }
            if acked { offset = end }
        }
    }

    private func receive(timeout: Double) throws -> NCIncomingMessage? {
        if let m = popMessage() { return m }
        if let pkt = try readPacket(timeout: timeout) {
            try accept(pkt)
        }
        return popMessage()
    }
}
