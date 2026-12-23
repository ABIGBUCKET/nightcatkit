// SPDX-License-Identifier: GPL-3.0-only
//
//  NCVirtualTransport.h
//  CoreAccessories 虚拟配件传输桥。
//  机制逆向自 Reloc（dev.reloc.ios）：通过私有框架 CoreAccessories 的
//  ACCTransportClient 发布一个 socketpair 虚拟传输端点，让 iOS 认为有
//  一个真实的（MFi GPS）配件接入，再在链路上跑 iAP2 协议注入定位。

#import <Foundation/Foundation.h>
#import <sys/socket.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, NCVirtualEvent) {
    NCVirtualEventConnected,        // endpoint/connection 发布成功，链路就绪
    NCVirtualEventIncoming,         // 收到 iPhone 侧发来的数据（iAP2 包）
    NCVirtualEventEndpointRemoved,
    NCVirtualEventConnectionRemoved,
    NCVirtualEventClosed,
};

/// 事件回调（内部队列串行）。
typedef void (^NCVirtualEventHandler)(NCVirtualEvent event, NSString * _Nullable detail, NSData * _Nullable data);

extern NSString * const NCVirtualErrorDomain;

@interface NCStreamSocket : NSObject
/// 从现有 fd 构造（接管所有权，close 由本类负责）。
- (nullable instancetype)initWithFileDescriptor:(int)fd error:(NSError * _Nullable * _Nullable)error;
- (BOOL)isClosed;
/// 写入全部数据；timeout 秒内未完成视为失败。
- (BOOL)writeData:(NSData *)data timeout:(NSTimeInterval)timeout error:(NSError * _Nullable * _Nullable)error;
/// 精确读取 length 字节；返回 nil 表示超时/关闭（timedOut 有值）。
- (nullable NSData *)readExactLength:(NSUInteger)length timeout:(NSTimeInterval)timeout timedOut:(bool *)timedOut error:(NSError * _Nullable * _Nullable)error;
/// 读当前可用的全部数据（流语义：有多少读多少，不凑满；超时无数据返回 nil）。
- (nullable NSData *)readAvailableMaxLength:(NSUInteger)maxLength timeout:(NSTimeInterval)timeout timedOut:(bool *)timedOut error:(NSError * _Nullable * _Nullable)error;
- (void)nudge;   // 唤醒阻塞读（shutdown 触发唤醒）
- (void)close;
@end

/// 虚拟配件传输。初始化成功后本端是「配件侧」，iPhone 的 locationd /
/// CoreAccessories 认为一个真实配件接入了。
@interface NCVirtualTransport : NSObject

@property(nonatomic, readonly, nullable) NSString *connectionUUID;
@property(nonatomic, readonly, nullable) NSString *endpointUUID;
/// 配件侧流（对端 socketpair fd 归 CoreAccessories）。
@property(nonatomic, readonly, strong, nullable) NCStreamSocket *socket;
/// 最近一次失败的诊断信息（error.virtual.* 语义同 Reloc）。
@property(nonatomic, readonly, copy) NSString * _Nullable lastDiagnostic;

- (nullable instancetype)initWithEventHandler:(NCVirtualEventHandler)handler error:(NSError * _Nullable * _Nullable)error;

/// 便捷工厂：Swift 侧用这个拿完整错误（nullable init 的 error 出参会被 Swift 剥掉）。
+ (nullable NCVirtualTransport *)createTransportWithEventHandler:(NCVirtualEventHandler)handler error:(NSError * _Nullable * _Nullable)error;

/// 配件侧 → iPhone 方向发送。
- (BOOL)forwardData:(NSData *)data error:(NSError * _Nullable * _Nullable)error;

- (void)close;

@end

NS_ASSUME_NONNULL_END
