// SPDX-License-Identifier: GPL-3.0-only
//
//  NCIAP2Wire.h
//  iAP2 链路层 / 会话层 / 参数层编解码（对应 Reloc 的 RLIAP2Wire.m）。
//
//  iAP2 Link Packet（按 Apple 公开 iAP2 规范实现）：
//    Sync 0xFF 0xFA | Length(2, LE) | Checksum(1) | Payload
//    Length = Length 字段之后（含 Checksum 与 Payload）的总字节数
//    Checksum = 2 的补数负数 of 前面所有字节 8 位累加
//  Session Packet（Payload 部分）：
//    SessionID(1) | Control(1) | [Sequence(2, LE)] | [Acknowledgement(2, LE)] | Data
//  Parameter（消息与控制参数通用 TLV）：
//    ParamID(2, LE) | Length(2, LE) | Value

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const NCIAP2ErrorDomain;

// 控制包 Control 字节（Session 0）
extern uint8_t const NCIAP2ControlSYN;
extern uint8_t const NCIAP2ControlSYNACK;
extern uint8_t const NCIAP2ControlACK;
extern uint8_t const NCIAP2ControlRST;
// 会话数据包 Control 标志
extern uint8_t const NCIAP2ControlData;
extern uint8_t const NCIAP2ControlEvent;

@interface NCIAP2Packet : NSObject
@property(nonatomic, assign) uint8_t session;
@property(nonatomic, assign) uint8_t control;
@property(nonatomic, assign) uint16_t sequence;
@property(nonatomic, assign) uint16_t acknowledgement;
@property(nonatomic, strong) NSData *payload;
@end

@interface NCIAP2Parameter : NSObject
@property(nonatomic, assign) uint16_t identifier;
@property(nonatomic, strong) NSData *data;
+ (instancetype)parameterWithID:(uint16_t)identifier data:(NSData *)data NS_SWIFT_NAME(init(identifier:data:));
+ (instancetype)textParameterWithID:(uint16_t)identifier string:(NSString *)string NS_SWIFT_NAME(init(identifier:string:));
+ (instancetype)u16ParameterWithID:(uint16_t)identifier value:(uint16_t)value NS_SWIFT_NAME(init(identifier:value:));
+ (instancetype)u32ParameterWithID:(uint16_t)identifier value:(uint32_t)value NS_SWIFT_NAME(init(identifier:value32:));
- (NSString *)textValue;
- (uint16_t)u16Value;
- (uint32_t)u32Value;
@end

@interface NCIAP2Message : NSObject
@property(nonatomic, assign) uint16_t identifier;
@property(nonatomic, strong) NSArray<NCIAP2Parameter *> *parameters;
@property(nonatomic, strong, nullable) NSData *rawBody;   // 非结构化消息体（如 NMEA）
+ (instancetype)messageWithID:(uint16_t)identifier parameters:(NSArray<NCIAP2Parameter *> *)parameters NS_SWIFT_NAME(init(identifier:parameters:));
+ (instancetype)messageWithID:(uint16_t)identifier rawBody:(NSData *)body NS_SWIFT_NAME(init(identifier:rawBody:));
/// 序列化为消息字节（MessageID + Parameters），或裸消息体直出。
- (NSData *)encoded;
@end

@interface NCIAP2MessageBuffer : NSObject
/// 增量喂入链路字节流，吐出完整解码包。
- (void)appendData:(NSData *)data;
/// 依次取出已解码的包（无则空数组）。
- (NSArray<NCIAP2Packet *> *)drainPackets;
- (void)reset;
@end

@interface NCIAP2Wire : NSObject
+ (NSData *)encodePacket:(NCIAP2Packet *)packet NS_SWIFT_NAME(encodePacket(_:));
+ (nullable NCIAP2Packet *)decodePacketFromData:(NSData *)data error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(decodePacket(data:error:));
+ (NSArray<NCIAP2Parameter *> *)parseParametersFromMessageBody:(NSData *)body fromOffset:(NSUInteger)offset NS_SWIFT_NAME(parseParameters(body:fromOffset:));
@end

NS_ASSUME_NONNULL_END
