// SPDX-License-Identifier: GPL-3.0-only
//
//  NCIAP2Wire.m
//  iAP2 链路层编解码实现（对应 Reloc 的 RLIAP2Wire.m / RLIAP2Packet /
//  RLIAP2Parameter / RLIAP2Message / RLIAP2MessageBuffer）。

#import "NCIAP2Wire.h"
#import <stdint.h>
#import <string.h>

NSString * const NCIAP2ErrorDomain = @"com.nightcat.iap2";

uint8_t const NCIAP2ControlSYN    = 0x00;
uint8_t const NCIAP2ControlSYNACK = 0x01;
uint8_t const NCIAP2ControlACK    = 0x02;
uint8_t const NCIAP2ControlRST    = 0x04;
uint8_t const NCIAP2ControlData   = 0x40;
uint8_t const NCIAP2ControlEvent  = 0x80;

static void NCPut16LE(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v & 0xFF); p[1] = (uint8_t)(v >> 8); }
static uint16_t NCGet16LE(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static void NCPut32LE(uint8_t *p, uint32_t v) { p[0]=(uint8_t)v; p[1]=(uint8_t)(v>>8); p[2]=(uint8_t)(v>>16); p[3]=(uint8_t)(v>>24); }
static uint32_t NCGet32LE(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24); }

static uint8_t NCChecksum(const uint8_t *bytes, NSUInteger length) {
    uint8_t sum = 0;
    for (NSUInteger i = 0; i < length; i++) sum = (uint8_t)(sum + bytes[i]);
    return (uint8_t)(0x100 - sum);   // 2 的补数负数
}

#pragma mark - Packet

@implementation NCIAP2Packet
@end

@implementation NCIAP2Wire

+ (NSData *)encodePacket:(NCIAP2Packet *)packet {
    BOOL hasSeqAck = (packet.control & (NCIAP2ControlData | NCIAP2ControlEvent)) != 0
        || packet.control == NCIAP2ControlSYN || packet.control == NCIAP2ControlSYNACK;
    NSMutableData *session = [NSMutableData data];
    uint8_t header[3] = { packet.session, packet.control, 0 };
    [session appendBytes:header length:2];
    if (hasSeqAck) {
        uint8_t sa[4];
        NCPut16LE(sa, packet.sequence);
        NCPut16LE(sa + 2, packet.acknowledgement);
        [session appendBytes:sa length:4];
    }
    [session appendData:packet.payload];

    NSMutableData *out = [NSMutableData data];
    const uint8_t sync[2] = {0xFF, 0xFA};
    [out appendBytes:sync length:2];
    uint8_t len[2];
    // Length = Checksum(1) + Session 部分长度
    NCPut16LE(len, (uint16_t)(1 + session.length));
    [out appendBytes:len length:2];
    uint8_t cks = NCChecksum(out.bytes, out.length);
    [out appendBytes:&cks length:1];
    [out appendData:session];
    return out;
}

+ (nullable NCIAP2Packet *)decodePacketFromData:(NSData *)data error:(NSError * _Nullable * _Nullable)error {
    const uint8_t *b = data.bytes;
    NSUInteger n = data.length;
    #define NC_FAIL(reason) do { \
        if (error) *error = [NSError errorWithDomain:NCIAP2ErrorDomain code:-1 \
                                            userInfo:@{NSLocalizedDescriptionKey:@(reason)}]; \
        return nil; \
    } while (0)
    if (n < 5) NC_FAIL("Truncated link header");
    if (b[0] != 0xFF || b[1] != 0xFA) NC_FAIL("Bad link marker");
    uint16_t length = NCGet16LE(b + 2);
    if (length < 1 || 2 + 2 + length > n) NC_FAIL("Bad link length");
    if (NCChecksum(b, 5) != b[4]) NC_FAIL("Bad link header checksum");
    const uint8_t *s = b + 5;
    NSUInteger slen = length - 1;
    if (slen < 2) NC_FAIL("Truncated session header");
    if (NCChecksum(s, slen) != s[slen - 1]) NC_FAIL("Bad link payload checksum");

    NCIAP2Packet *p = [NCIAP2Packet new];
    p.session = s[0];
    p.control = s[1];
    NSUInteger payloadOffset = 2;
    BOOL hasSeqAck = (p.control & (NCIAP2ControlData | NCIAP2ControlEvent)) != 0
        || p.control == NCIAP2ControlSYN || p.control == NCIAP2ControlSYNACK;
    if (hasSeqAck) {
        if (slen < 6) NC_FAIL("Truncated sequence/acknowledgement");
        p.sequence = NCGet16LE(s + 2);
        p.acknowledgement = NCGet16LE(s + 4);
        payloadOffset = 6;
    }
    // 会话包最后 1 字节为载荷校验（已整体验证），载荷到 slen-1 为止
    if (slen < payloadOffset + 1) NC_FAIL("Bad link payload");
    NSUInteger payloadLen = slen - 1 - payloadOffset;
    p.payload = [NSData dataWithBytes:s + payloadOffset length:payloadLen];
    #undef NC_FAIL
    return p;
}

+ (NSArray<NCIAP2Parameter *> *)parseParametersFromMessageBody:(NSData *)body fromOffset:(NSUInteger)offset {
    NSMutableArray *params = [NSMutableArray array];
    const uint8_t *b = body.bytes;
    NSUInteger n = body.length;
    NSUInteger i = offset;
    while (i + 4 <= n) {
        uint16_t pid = NCGet16LE(b + i);
        uint16_t len = NCGet16LE(b + i + 2);
        i += 4;
        if (len > n - i) break;   // 长度越界，丢弃残包
        NCIAP2Parameter *p = [NCIAP2Parameter new];
        p.identifier = pid;
        p.data = [NSData dataWithBytes:b + i length:len];
        [params addObject:p];
        i += len;
    }
    return params;
}

@end

#pragma mark - Parameter

@implementation NCIAP2Parameter
+ (instancetype)parameterWithID:(uint16_t)identifier data:(NSData *)data {
    NCIAP2Parameter *p = [self new];
    p.identifier = identifier;
    p.data = data ?: [NSData data];
    return p;
}
+ (instancetype)textParameterWithID:(uint16_t)identifier string:(NSString *)string {
    return [self parameterWithID:identifier data:[string dataUsingEncoding:NSUTF8StringEncoding]];
}
+ (instancetype)u16ParameterWithID:(uint16_t)identifier value:(uint16_t)value {
    uint8_t b[2]; NCPut16LE(b, value);
    return [self parameterWithID:identifier data:[NSData dataWithBytes:b length:2]];
}
+ (instancetype)u32ParameterWithID:(uint16_t)identifier value:(uint32_t)value {
    uint8_t b[4]; NCPut32LE(b, value);
    return [self parameterWithID:identifier data:[NSData dataWithBytes:b length:4]];
}
- (NSString *)textValue { return [[NSString alloc] initWithData:self.data encoding:NSUTF8StringEncoding]; }
- (uint16_t)u16Value { return self.data.length >= 2 ? NCGet16LE(self.data.bytes) : 0; }
- (uint32_t)u32Value { return self.data.length >= 4 ? NCGet32LE(self.data.bytes) : 0; }
@end

#pragma mark - Message

@implementation NCIAP2Message
+ (instancetype)messageWithID:(uint16_t)identifier parameters:(NSArray<NCIAP2Parameter *> *)parameters {
    NCIAP2Message *m = [self new];
    m.identifier = identifier;
    m.parameters = parameters ?: @[];
    m.rawBody = nil;
    return m;
}
+ (instancetype)messageWithID:(uint16_t)identifier rawBody:(NSData *)body {
    NCIAP2Message *m = [self new];
    m.identifier = identifier;
    m.parameters = @[];
    m.rawBody = body;
    return m;
}
- (NSData *)encoded {
    if (self.rawBody) return self.rawBody;
    NSMutableData *out = [NSMutableData data];
    uint8_t id2[2];
    NCPut16LE(id2, self.identifier);
    [out appendBytes:id2 length:2];
    for (NCIAP2Parameter *p in self.parameters) {
        uint8_t h[4];
        NCPut16LE(h, p.identifier);
        NCPut16LE(h + 2, (uint16_t)p.data.length);
        [out appendBytes:h length:4];
        [out appendData:p.data];
    }
    return out;
}
@end

#pragma mark - MessageBuffer

@implementation NCIAP2MessageBuffer {
    NSMutableData *_buffer;
    NSMutableArray<NCIAP2Packet *> *_pending;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _buffer = [NSMutableData data];
    _pending = [NSMutableArray array];
    return self;
}

- (void)reset {
    [_buffer setLength:0];
    [_pending removeAllObjects];
}

- (void)appendData:(NSData *)data {
    [_buffer appendData:data];
    const uint8_t *b = _buffer.bytes;
    NSUInteger n = _buffer.length;
    NSUInteger i = 0;
    while (n - i >= 5) {
        if (b[i] != 0xFF || b[i + 1] != 0xFA) { i++; continue; }   // 丢字节重同步
        uint16_t length = NCGet16LE(b + i + 2);
        if (length < 5 || n - i < 2 + length) break;               // 不完整，等待更多
        NSData *frame = [NSData dataWithBytes:b + i length:length + 2];
        NSError *err = nil;
        NCIAP2Packet *p = [NCIAP2Wire decodePacketFromData:frame error:&err];
        if (p) [_pending addObject:p];
        i += length + 2;
    }
    if (i > 0) [_buffer replaceBytesInRange:NSMakeRange(0, i) withBytes:NULL length:0];
}

- (NSArray<NCIAP2Packet *> *)drainPackets {
    NSArray *out = [_pending copy];
    [_pending removeAllObjects];
    return out;
}

@end
