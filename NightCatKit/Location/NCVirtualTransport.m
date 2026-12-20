// SPDX-License-Identifier: GPL-3.0-only
//
//  NCVirtualTransport.m
//  CoreAccessories 虚拟配件传输（机制逆向自 Reloc，dev.reloc.ios）。
//
//  关键调用链（从 Reloc 二进制交叉验证的 ObjC 选择子）：
//  ACCTransportClient.sharedClient
//    → createConnectionWithType:andIdentifier:
//    → createEndpointWithTransportType:andProtocol:andIdentifier:
//        andDataOutHandler:forConnectionWithUUID:publishConnection:
//    → publishConnectionWithUUID:
//    （配件→手机方向）processIncomingData:forEndpointWithUUID:
//    （拆除）destroyEndpointWithUUID: / destroyConnectionWithUUID:
//
//  传输类型 socketpair：创建一对 AF_UNIX 流套接字，一端交给
//  CoreAccessories 当作配件硬件链路，另一端由本类持有当作配件侧。

#import "NCVirtualTransport.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <poll.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>

NSString * const NCVirtualErrorDomain = @"com.nightcat.virtual";

// 可调参数：与真机行为对齐时只改这里。
static NSString * const NCTransportType   = @"socketpair";
static NSString * const NCTransportProto  = @"iap2";
static NSString * const NCEndpointIdentifier = @"com.nightcat.virtual.gps";

#pragma mark - NCStreamSocket

@implementation NCStreamSocket {
    int _fd;
    dispatch_queue_t _queue;
}

- (nullable instancetype)initWithFileDescriptor:(int)fd error:(NSError * _Nullable * _Nullable)error {
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NCVirtualErrorDomain code:-1
                                            userInfo:@{NSLocalizedDescriptionKey:@"invalid fd"}];
        return nil;
    }
    if (!(self = [super init])) return nil;
    _fd = fd;
    _queue = dispatch_queue_create("com.nightcat.virtual.stream", DISPATCH_QUEUE_SERIAL);
    // 关闭 SIGPIPE：写对端已关闭的 socket 不再炸进程
    int nosigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));
    return self;
}

- (BOOL)isClosed { return _fd < 0; }

- (void)dealloc { [self close]; }

- (void)close {
    dispatch_sync(_queue, ^{
        if (self->_fd >= 0) { ::close(self->_fd); self->_fd = -1; }
    });
}

- (void)nudge {
    dispatch_async(_queue, ^{
        if (self->_fd >= 0) ::shutdown(self->_fd, SHUT_RDWR);
    });
}

- (BOOL)writeData:(NSData *)data timeout:(NSTimeInterval)timeout error:(NSError * _Nullable * _Nullable)error {
    __block BOOL ok = NO;
    __block NSError *err = nil;
    dispatch_sync(_queue, ^{
        if (self->_fd < 0) { err = [NSError errorWithDomain:NCVirtualErrorDomain code:-2
                                                   userInfo:@{NSLocalizedDescriptionKey:@"socket closed"}]; return; }
        const uint8_t *bytes = data.bytes;
        NSUInteger remaining = data.length;
        struct pollfd pfd = { .fd = self->_fd, .events = POLLOUT };
        while (remaining > 0) {
            int pr = poll(&pfd, 1, (int)(timeout * 1000));
            if (pr <= 0) { err = [NSError errorWithDomain:NCVirtualErrorDomain code:-3
                                                 userInfo:@{NSLocalizedDescriptionKey:@"socket write timed out"}]; return; }
            ssize_t n = write(self->_fd, bytes, remaining);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { err = [NSError errorWithDomain:NCVirtualErrorDomain code:-4
                                                userInfo:@{NSLocalizedDescriptionKey:
                                                    [NSString stringWithFormat:@"socket write failed: %s", strerror(errno)]}]; return; }
            bytes += n; remaining -= (NSUInteger)n;
        }
        ok = YES;
    });
    if (error) *error = err;
    return ok;
}

- (nullable NSData *)readExactLength:(NSUInteger)length timeout:(NSTimeInterval)timeout timedOut:(bool *)timedOut error:(NSError * _Nullable * _Nullable)error {
    NSMutableData *out = [NSMutableData dataWithLength:length];
    uint8_t *bytes = out.mutableBytes;
    NSUInteger got = 0;
    __block BOOL timed = NO, failed = NO;
    dispatch_sync(_queue, ^{
        if (self->_fd < 0) { failed = YES; return; }
        struct pollfd pfd = { .fd = self->_fd, .events = POLLIN };
        while (got < length) {
            int pr = poll(&pfd, 1, (int)(timeout * 1000));
            if (pr < 0 && errno == EINTR) continue;
            if (pr <= 0) { timed = YES; return; }
            ssize_t n = read(self->_fd, bytes + got, length - got);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { failed = YES; return; }   // 对端关闭或错误
            got += (NSUInteger)n;
        }
    });
    if (timedOut) *timedOut = timed;
    if (error) *error = failed
        ? [NSError errorWithDomain:NCVirtualErrorDomain code:-5
                          userInfo:@{NSLocalizedDescriptionKey:@"peer closed local stream"}]
        : nil;
    if (failed) return nil;
    if (timed) return nil;
    return out;
}

@end

#pragma mark - NCVirtualTransport

@interface NCVirtualTransport ()
@property(nonatomic, copy) NSString * _Nullable connectionUUID;
@property(nonatomic, copy) NSString * _Nullable endpointUUID;
@property(nonatomic, strong) NCStreamSocket *socket;
@property(nonatomic, copy) NSString * _Nullable lastDiagnostic;
@property(nonatomic, copy) NCVirtualEventHandler handler;
@property(nonatomic, assign) void *client;          // ACCTransportClient 实例
@property(nonatomic, assign) id connection;         // 连接对象
@property(nonatomic, assign) void *handle;          // dlopen 句柄
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, assign) int deviceFD;          // 交给 CoreAccessories 的那端
@end

@implementation NCVirtualTransport

static NSString *NCDiag(NSString *key, NSString *detail) {
    return detail ? [NSString stringWithFormat:@"%@: %@", key, detail] : key;
}

- (nullable instancetype)initWithEventHandler:(NCVirtualEventHandler)handler error:(NSError * _Nullable * _Nullable)error {
    if (!(self = [super init])) return nil;
    _handler = [handler copy];
    _eventQueue = dispatch_queue_create("com.nightcat.virtual.events", DISPATCH_QUEUE_SERIAL);
    _deviceFD = -1;

    NSError *err = [self setUpCoreAccessories];
    if (err) {
        if (error) *error = err;
        return nil;
    }
    if (error) *error = nil;
    return self;
}

+ (nullable NCVirtualTransport *)createTransportWithEventHandler:(NCVirtualEventHandler)handler error:(NSError * _Nullable * _Nullable)error {
    return [[self alloc] initWithEventHandler:handler error:error];
}

- (void)emit:(NCVirtualEvent)event detail:(NSString * _Nullable)detail data:(NSData * _Nullable)data {    NCVirtualEventHandler h = _handler;
    if (!h) return;
    dispatch_async(_eventQueue, ^{ h(event, detail, data); });
}

// dlopen CoreAccessories 并解析 ACCTransportClient；失败逐级报诊断。
- (nullable NSError *)setUpCoreAccessories {
    _handle = dlopen("/System/Library/PrivateFrameworks/CoreAccessories.framework/CoreAccessories", RTLD_LAZY | RTLD_LOCAL);
    if (!_handle) return [NSError errorWithDomain:NCVirtualErrorDomain code:1
                                         userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_framework"}];

    Class clientClass = NSClassFromString(@"ACCTransportClient");
    if (!clientClass) return [NSError errorWithDomain:NCVirtualErrorDomain code:2
                                             userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_client"}];

    SEL sharedSel = NSSelectorFromString(@"sharedClient");
    if (![clientClass respondsToSelector:sharedSel]) {
        return [NSError errorWithDomain:NCVirtualErrorDomain code:3
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_client(sharedClient)"}];
    }
    id client = ((id(*)(id, SEL))objc_msgSend)(clientClass, sharedSel);
    if (!client) return [NSError errorWithDomain:NCVirtualErrorDomain code:3
                                        userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_client(instance)"}];
    _client = (__bridge void *)client;

    // socketpair：一端给 CoreAccessories（当作配件硬件），一端自己持有
    int fds[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, fds) != 0) {
        return [NSError errorWithDomain:NCVirtualErrorDomain code:4
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.socketpair"}];
    }
    int ours = fds[0], theirs = fds[1];
    _deviceFD = theirs;

    NSString *uuid = [[NSUUID UUID] UUIDString];
    NSString *endpointUUID = [[NSUUID UUID] UUIDString];

    // createConnectionWithType:andIdentifier:
    SEL createConn = NSSelectorFromString(@"createConnectionWithType:andIdentifier:");
    if (![client respondsToSelector:createConn]) {
        ::close(theirs); ::close(ours);
        return [NSError errorWithDomain:NCVirtualErrorDomain code:5
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_conn(missing selector)"}];
    }
    __weak typeof(self) wself = self;
    // createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:
    SEL createEndpoint = NSSelectorFromString(@"createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:");
    if (![client respondsToSelector:createEndpoint]) {
        ::close(theirs); ::close(ours);
        return [NSError errorWithDomain:NCVirtualErrorDomain code:7
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_endpoint(missing selector)"}];
    }

    id connection = ((id(*)(id, SEL, NSString *, NSString *))objc_msgSend)
        (client, createConn, NCTransportType, uuid);
    if (!connection) {
        ::close(theirs); ::close(ours);
        return [NSError errorWithDomain:NCVirtualErrorDomain code:6
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_conn(nil)"}];
    }
    _connection = connection;
    _connectionUUID = uuid;

    __weak id weakConn = connection;
    void (^dataOutHandler)(NSData *, NSString *) = ^(NSData *data, NSString *endpointUUIDIn) {
        // iPhone → 配件方向的数据
        __strong typeof(wself) sself = wself;
        if (!sself) return;
        [sself emit:NCVirtualEventIncoming detail:endpointUUIDIn ?: @"" data:data];
    };

    id endpoint = ((id(*)(id, SEL, NSString *, NSString *, NSString *, id, NSString *, BOOL))objc_msgSend)
        (client, createEndpoint,
         NCTransportType,          // transportType
         NCTransportProto,         // protocol
         NCEndpointIdentifier,     // identifier
         dataOutHandler,           // andDataOutHandler
         endpointUUID,             // forConnectionWithUUID
         YES);                     // publishConnection
    if (!endpoint) {
        return [NSError errorWithDomain:NCVirtualErrorDomain code:8
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_endpoint(nil)"}];
    }
    _endpointUUID = endpointUUID;

    // publishConnectionWithUUID:
    SEL publish = NSSelectorFromString(@"publishConnectionWithUUID:");
    if ([client respondsToSelector:publish]) {
        ((BOOL(*)(id, SEL, NSString *))objc_msgSend)(client, publish, uuid);
    }

    // 配件侧 socket
    NSError *sockErr = nil;
    NCStreamSocket *sock = [[NCStreamSocket alloc] initWithFileDescriptor:ours error:&sockErr];
    if (!sock) { _lastDiagnostic = sockErr.localizedDescription; return sockErr; }
    _socket = sock;

    [self emit:NCVirtualEventConnected detail:endpointUUID data:nil];
    return nil;
}

/// 配件 → iPhone 方向：经由 CoreAccessories 端点送入系统。
- (BOOL)forwardData:(NSData *)data error:(NSError * _Nullable * _Nullable)error {
    // 优先走 socketpair（CoreAccessories 从另一端读），
    // 同时尝试 processIncomingData 注入端点（不同固件走不同路径，双保险）。
    NSError *sockErr = nil;
    BOOL sockOK = [_socket writeData:data timeout:2.0 error:&sockErr];
    if (sockOK) { if (error) *error = nil; return YES; }

    SEL inject = NSSelectorFromString(@"processIncomingData:forEndpointWithUUID:");
    id client = (__bridge id)_client;
    if (_endpointUUID && [client respondsToSelector:inject]) {
        BOOL ok = ((BOOL(*)(id, SEL, NSData *, NSString *))objc_msgSend)(client, inject, data, _endpointUUID);
        if (ok) { if (error) *error = nil; return YES; }
        _lastDiagnostic = @"virtual_accessory_input_rejected";
    } else {
        _lastDiagnostic = sockErr.localizedDescription;
    }
    if (error) *error = [NSError errorWithDomain:NCVirtualErrorDomain code:9
                                        userInfo:@{NSLocalizedDescriptionKey:_lastDiagnostic ?: @"virtual_accessory_output_failed"}];
    return NO;
}

- (void)close {
    id client = (__bridge id)_client;
    SEL destroyEndpoint = NSSelectorFromString(@"destroyEndpointWithUUID:");
    SEL destroyConnection = NSSelectorFromString(@"destroyConnectionWithUUID:");
    if (_endpointUUID && [client respondsToSelector:destroyEndpoint]) {
        ((void(*)(id, SEL, NSString *))objc_msgSend)(client, destroyEndpoint, _endpointUUID);
    }
    if (_connectionUUID && [client respondsToSelector:destroyConnection]) {
        ((void(*)(id, SEL, NSString *))objc_msgSend)(client, destroyConnection, _connectionUUID);
    }
    [_socket close];
    if (_deviceFD >= 0) { ::close(_deviceFD); _deviceFD = -1; }
    [self emit:NCVirtualEventClosed detail:nil data:nil];
}

@end
