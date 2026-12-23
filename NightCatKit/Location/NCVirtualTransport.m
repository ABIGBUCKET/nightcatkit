// SPDX-License-Identifier: GPL-3.0-only
//
//  NCVirtualTransport.m
//  CoreAccessories 虚拟配件传输（机制逆向自 Reloc，dev.reloc.ios）。
//
//  调用链与参数全部从 Reloc arm64 反汇编实证（v1.9.23）：
//    connection = [client createConnectionWithType:(int)0 andIdentifier:(NSString *)identifier]
//    endpoint   = [client createEndpointWithTransportType:(int)5 andProtocol:(int)4
//                    andIdentifier:(NSString *)identifier andDataOutHandler:(block)
//                    forConnectionWithUUID:(id)connection publishConnection:(BOOL)NO]
//    [client publishConnectionWithUUID:(id)connection]
//    （配件→手机）[client processIncomingData:(id)data forEndpointWithUUID:(id)endpoint]
//    （拆除）    destroyEndpointWithUUID:(id)endpoint / destroyConnectionWithUUID:(id)connection
//
//  ABI 校验（Reloc 的 HasSignature）：CoreAccessories 声明的类型编码必须为
//    createConnection:  ret @  args i,@        ← transportType 是 int，不是字符串！
//    createEndpoint:    ret @  args i,i,@,@?,@,B
//    其余：             ret B  args @ / @,@
//
//  数据流向（与 Reloc 完全一致的 socketpair 回环桥）：
//    配件→手机：write(ours) → theirs 可读 → 读循环 → processIncomingData: 注入 CA
//    手机→配件：CA 调 dataOutHandler → write(theirs) → ours 可读 → IAP2Link 读
//    探测：发布后向 ours 写 6 字节 [55 FF 02 00 EE 10]，期待经 CA 回环原样读回
//    （Reloc 同款 detection 确认，1.5s 超时，最多重试 3 次）。

#import "NCVirtualTransport.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/time.h>
#import <poll.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>

NSString * const NCVirtualErrorDomain = @"com.nightcat.virtual";

// 可调参数（与 Reloc 反汇编值一致；联调对齐时只改这里）。
static const int NCConnectionType          = 0;      // createConnectionWithType（int！）
static const int NCEndpointTransportType   = 5;      // createEndpointWithTransportType（int！）
static const int NCEndpointProtocol        = 4;      // andProtocol（int！）
static NSString * const NCEndpointPrefix   = @"com.nightcat.virtual.";
// Reloc 发布后用于回环探测的 6 字节链路包（CoreAccessories 原样回显）。
static const uint8_t NCEchoPacket[6] = {0xFF, 0x55, 0x02, 0x00, 0xEE, 0x10};  // 对齐 Reloc：FF 55 开头（iAP2 Link 重置探测包）；之前误写 55 FF 导致 CA 不回显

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
        if (self->_fd >= 0) { close(self->_fd); self->_fd = -1; }
    });
}

- (void)nudge {
    dispatch_async(_queue, ^{
        if (self->_fd >= 0) shutdown(self->_fd, SHUT_RDWR);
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
    __block NSUInteger got = 0;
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

/// 读当前可用的全部数据（流语义：有多少读多少，不凑满；超时无数据返回 nil）。
- (nullable NSData *)readAvailableMaxLength:(NSUInteger)maxLength timeout:(NSTimeInterval)timeout timedOut:(bool *)timedOut error:(NSError * _Nullable * _Nullable)error {
    NSMutableData *out = [NSMutableData data];
    __block BOOL timed = NO, failed = NO;
    dispatch_sync(_queue, ^{
        uint8_t stack[8192];
        if (self->_fd < 0) { failed = YES; return; }
        struct pollfd pfd = { .fd = self->_fd, .events = POLLIN };
        int pr = poll(&pfd, 1, (int)(timeout * 1000));
        if (pr < 0 && errno == EINTR) pr = poll(&pfd, 1, (int)(timeout * 1000));
        if (pr <= 0) { timed = YES; return; }
        while (out.length < maxLength) {
            ssize_t n = read(self->_fd, stack, sizeof(stack));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { failed = YES; return; }   // 对端关闭
            [out appendBytes:stack length:(NSUInteger)n];
            struct pollfd again = { .fd = self->_fd, .events = POLLIN };
            if (poll(&again, 1, 0) <= 0) break;     // 暂无更多数据
        }
    });
    if (timedOut) *timedOut = timed;
    if (error) *error = failed
        ? [NSError errorWithDomain:NCVirtualErrorDomain code:-5
                          userInfo:@{NSLocalizedDescriptionKey:@"peer closed local stream"}]
        : nil;
    if (failed) return nil;
    if (timed && out.length == 0) return nil;
    return out;
}

@end

#pragma mark - NCVirtualTransport

// 写入 Swift 侧 LogStore（注入页「查看全部日志」可读）。
// 注意：LogStore 是纯 Swift 类（非 NSObject、shared/append 无 ObjC selector），
// 用 objc_msgSend 调它会 EXC_BAD_ACCESS 崩溃（build29 闪退真凶）。
// 改为 post LogStore 已监听的统一通知（NightCat.worse_query.log，取 userInfo["message"]），
// 线程安全，也是项目约定的跨语言日志入口。
static void NCLog(NSString *msg) {
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NightCat.worse_query.log"
                                                        object:nil
                                                      userInfo:@{@"message": msg ?: @""}];
}

static NSString *NCHexPrefix(NSData *d, NSUInteger n) {
    NSMutableString *s = [NSMutableString string];
    const uint8_t *b = d.bytes;
    for (NSUInteger i = 0; i < n && i < d.length; i++) [s appendFormat:@"%02X", b[i]];
    return s;
}

@interface NCVirtualTransport ()
@property(nonatomic, copy) NSString * _Nullable connectionUUID;
@property(nonatomic, copy) NSString * _Nullable endpointUUID;
@property(nonatomic, strong) NCStreamSocket *socket;
@property(nonatomic, copy) void (^ _Nullable dataOutHandler)(NSString * _Nullable connection, NSString * _Nullable endpoint, NSData * _Nullable data);
@property(nonatomic, copy) NSString * _Nullable lastDiagnostic;
@property(nonatomic, copy) NCVirtualEventHandler handler;
@property(nonatomic, assign) void *client;          // ACCTransportClient 实例
@property(nonatomic, strong) id connection;         // createConnection 返回的对象
@property(nonatomic, strong) id endpoint;           // createEndpoint 返回的对象
@property(nonatomic, assign) void *handle;          // dlopen 句柄
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, assign) int deviceFD;          // theirs：读循环 ↔ processIncomingData
@property(nonatomic, strong) dispatch_queue_t deviceQueue;
@property(nonatomic, assign) int probeFD;           // ours：探测期临时持有，之后交 NCStreamSocket
@end

@implementation NCVirtualTransport {
    volatile BOOL _closed;
}

- (nullable instancetype)initWithEventHandler:(NCVirtualEventHandler)handler error:(NSError * _Nullable * _Nullable)error {
    if (!(self = [super init])) return nil;
    _handler = [handler copy];
    _eventQueue = dispatch_queue_create("com.nightcat.virtual.events", DISPATCH_QUEUE_SERIAL);
    _deviceFD = -1;
    _probeFD = -1;
    _deviceQueue = dispatch_queue_create("com.nightcat.virtual.device", DISPATCH_QUEUE_SERIAL);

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

- (void)emit:(NCVirtualEvent)event detail:(NSString * _Nullable)detail data:(NSData * _Nullable)data {
    NCVirtualEventHandler h = _handler;
    if (!h) return;
    dispatch_async(_eventQueue, ^{ h(event, detail, data); });
}

// 校验 CoreAccessories 声明的方法签名（对应 Reloc 的 HasSignature / incompatible_abi）。
// 返回 nil 表示匹配；否则返回含期望/实际编码的诊断描述。
- (nullable NSString *)signatureMismatch:(id)client sel:(NSString *)selName
                               expectRet:(NSString *)ret expectArgs:(NSArray<NSString *> *)args {
    SEL sel = NSSelectorFromString(selName);
    if (![client respondsToSelector:sel]) {
        return [NSString stringWithFormat:@"%@ missing", selName];
    }
    NSMethodSignature *sig = [client methodSignatureForSelector:sel];
    if (!sig) return [NSString stringWithFormat:@"%@ no signature", selName];
    if (strncmp(sig.methodReturnType, ret.UTF8String, strlen(ret.UTF8String)) != 0) {
        return [NSString stringWithFormat:@"%@ ret!=%@(%s)", selName, ret, sig.methodReturnType];
    }
    if ((NSUInteger)sig.numberOfArguments != args.count + 2) {
        return [NSString stringWithFormat:@"%@ argc%lu!=%lu", selName,
                (unsigned long)sig.numberOfArguments, (unsigned long)args.count + 2];
    }
    for (NSUInteger i = 0; i < args.count; i++) {
        const char *want = args[i].UTF8String;
        const char *got = [sig getArgumentTypeAtIndex:i + 2];
        if (strncmp(want, got, strlen(want)) != 0) {
            return [NSString stringWithFormat:@"%@ arg%lu!=%@(%s)", selName, (unsigned long)i, want, got];
        }
    }
    return nil;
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

    // ABI 校验（Reloc 的 HasSignature 流程；v1.9.23 起参数必须按 int 传）
    NSString *bad = [self signatureMismatch:client sel:@"createConnectionWithType:andIdentifier:"
                                  expectRet:@"@" expectArgs:@[@"i", @"@"]];
    if (!bad) bad = [self signatureMismatch:client sel:@"createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:"
                                  expectRet:@"@" expectArgs:@[@"i", @"i", @"@", @"@?", @"@", @"B"]];
    if (!bad) bad = [self signatureMismatch:client sel:@"publishConnectionWithUUID:"
                                  expectRet:@"B" expectArgs:@[@"@"]];
    if (!bad) bad = [self signatureMismatch:client sel:@"processIncomingData:forEndpointWithUUID:"
                                  expectRet:@"B" expectArgs:@[@"@", @"@"]];
    if (!bad) bad = [self signatureMismatch:client sel:@"destroyEndpointWithUUID:"
                                  expectRet:@"B" expectArgs:@[@"@"]];
    if (!bad) bad = [self signatureMismatch:client sel:@"destroyConnectionWithUUID:"
                                  expectRet:@"B" expectArgs:@[@"@"]];
    if (bad) {
        _lastDiagnostic = bad;
        NCLog([NSString stringWithFormat:@"[virtual] ABI 校验失败：%@", bad]);
        return [NSError errorWithDomain:NCVirtualErrorDomain code:11
                               userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"error.virtual.incompatible_abi(%@)", bad]}];
    }
    NCLog(@"[virtual] ABI 校验通过（6 个选择子签名匹配）");

    // socketpair：ours = 配件侧（IAP2Link 用），theirs = 读循环桥接 processIncomingData
    int fds[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, fds) != 0) {
        return [NSError errorWithDomain:NCVirtualErrorDomain code:4
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.socketpair"}];
    }
    int ours = fds[0], theirs = fds[1];
    _deviceFD = theirs;
    _probeFD = ours;

    // 与 Reloc 一致的 socket 调优
    int bufSize = 0x10000;                       // 64KB
    struct timeval sndTimeo = { .tv_sec = 2, .tv_usec = 0 };
    int nosigpipe = 1;
    setsockopt(theirs, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));
    setsockopt(theirs, SOL_SOCKET, SO_SNDTIMEO, &sndTimeo, sizeof(sndTimeo));
    setsockopt(theirs, SOL_SOCKET, SO_SNDBUF, &bufSize, sizeof(bufSize));
    setsockopt(theirs, SOL_SOCKET, SO_RCVBUF, &bufSize, sizeof(bufSize));
    setsockopt(ours,   SOL_SOCKET, SO_SNDBUF, &bufSize, sizeof(bufSize));
    setsockopt(ours,   SOL_SOCKET, SO_RCVBUF, &bufSize, sizeof(bufSize));

    NSString *identifier = [NCEndpointPrefix stringByAppendingString:[[NSUUID UUID] UUIDString]];

    // dataOutHandler：CoreAccessories → 配件方向的数据写入 theirs fd，
    // 数据落到 ours 由 IAP2Link 的读循环消费（与 Reloc 的 receiveData: 一致）。
    // ⚠️ 直接在回调线程写（不能派发到 _deviceQueue——那是读循环的常驻队列，会死锁）。
    // 参数顺序防御：不同固件可能以 (NSData*, NSString*) 或 (NSString*, NSData*) 调用。
    __weak typeof(self) wself = self;
    // ⚠️ 必须 self 强引用（copy 到堆）：否则是栈 block，setUpCoreAccessories 返回后栈帧销毁，
    // CA 后续回调 dataOutHandler 会拿到无效 block（这是回环 0B / no_detection 的关键嫌疑）。
    self.dataOutHandler = ^(NSString *connection, NSString *endpoint, NSData *data) {
        __strong typeof(wself) sself = wself;
        NCLog([NSString stringWithFormat:@"[virtual] dataOutHandler 被调用 data=%@ (%luB)",
              NSStringFromClass([data class]),
              (unsigned long)([data isKindOfClass:[NSData class]] ? data.length : 0)]);
        if (!sself || sself->_closed) return;
        if (![data isKindOfClass:[NSData class]] || data.length == 0) return;
        NCLog([NSString stringWithFormat:@"[virtual] CA→配件 %luB: %@",
              (unsigned long)data.length, NCHexPrefix(data, 16)]);
        const uint8_t *bytes = data.bytes;
        NSUInteger remaining = data.length;
        int fd = sself->_deviceFD;
        while (remaining > 0) {
            ssize_t n = write(fd, bytes, remaining);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { NCLog(@"[virtual] CA→配件 write 失败"); break; }
            bytes += n; remaining -= (NSUInteger)n;
        }
    };

    SEL createConn = NSSelectorFromString(@"createConnectionWithType:andIdentifier:");
    SEL createEndpoint = NSSelectorFromString(@"createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:");

    // createConnectionWithType:(int)0 andIdentifier:(NSString *)identifier
    id connection = ((id(*)(id, SEL, int, NSString *))objc_msgSend)
        (client, createConn, NCConnectionType, identifier);
    if (!connection) {
        close(theirs); close(ours);
        _deviceFD = -1; _probeFD = -1;
        NCLog(@"[virtual] createConnection 失败");
        return [NSError errorWithDomain:NCVirtualErrorDomain code:6
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_conn(nil)"}];
    }
    _connection = connection;
    NCLog(@"[virtual] createConnection 成功（type=0）");

    id endpoint = ((id(*)(id, SEL, int, int, NSString *, id, id, BOOL))objc_msgSend)
        (client, createEndpoint,
         NCEndpointTransportType,  // transportType（int 5）
         NCEndpointProtocol,       // protocol（int 4）
         identifier,               // identifier
         self.dataOutHandler,      // andDataOutHandler（堆 block，self 强引用，避免悬垂）
         connection,               // forConnectionWithUUID（connection 对象！不是 UUID 字符串）
         NO);                      // publishConnection:NO，之后单独 publish
    if (!endpoint) {
        close(theirs); close(ours);
        _deviceFD = -1; _probeFD = -1;
        NCLog(@"[virtual] createEndpoint 失败");
        return [NSError errorWithDomain:NCVirtualErrorDomain code:8
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.create_endpoint(nil)"}];
    }
    _endpoint = endpoint;
    NCLog(@"[virtual] createEndpoint 成功（transport=5 protocol=4）");
    _connectionUUID = identifier;
    _endpointUUID = identifier;

    // publishConnectionWithUUID:(id)connection
    SEL publish = NSSelectorFromString(@"publishConnectionWithUUID:");
    BOOL published = [client respondsToSelector:publish] &&
        ((BOOL(*)(id, SEL, id))objc_msgSend)(client, publish, connection);
    NCLog(published ? @"[virtual] publishConnection 成功" : @"[virtual] publishConnection 返回 NO");
    if (!published) {
        _lastDiagnostic = @"publish_connection_rejected";
    }

    // 读循环：theirs fd → processIncomingData: 注入 CoreAccessories（配件→手机桥）
    [self startDeviceReadLoop];

    // 回环探测（Reloc 的 detection）：6 字节包经 CA 原样回来才算连通
    NSError *detectErr = [self runEchoDetection];
    if (detectErr) {
        [self close];
        return detectErr;
    }

    // 探测完成后把 ours 交给 NCStreamSocket（所有权移交）
    NSError *sockErr = nil;
    NCStreamSocket *sock = [[NCStreamSocket alloc] initWithFileDescriptor:_probeFD error:&sockErr];
    if (!sock) {
        [self close];
        return sockErr ?: [NSError errorWithDomain:NCVirtualErrorDomain code:-1
                                          userInfo:@{NSLocalizedDescriptionKey:@"socket init failed"}];
    }
    _probeFD = -1;   // 所有权已移交，避免 close 时重复关闭
    _socket = sock;

    [self emit:NCVirtualEventConnected detail:identifier data:nil];
    return nil;
}

// theirs fd 读循环：配件→手机方向数据注入 CoreAccessories。
- (void)startDeviceReadLoop {
    __weak typeof(self) wself = self;
    dispatch_async(_deviceQueue, ^{
        __strong typeof(wself) sself = wself;
        if (!sself) return;
        int fd = sself->_deviceFD;
        if (fd < 0) return;
        uint8_t buf[8192];
        while (!sself->_closed) {
            struct pollfd pfd = { .fd = fd, .events = POLLIN };
            int pr = poll(&pfd, 1, 500);
            if (sself->_closed) break;
            if (pr <= 0) continue;
            ssize_t n = read(fd, buf, sizeof(buf));
            if (n <= 0) break;
            NSData *data = [NSData dataWithBytes:buf length:(NSUInteger)n];
            id client = (__bridge id)sself->_client;
            id endpoint = sself->_endpoint;
            SEL inject = NSSelectorFromString(@"processIncomingData:forEndpointWithUUID:");
            if (client && endpoint && [client respondsToSelector:inject]) {
                BOOL ok = ((BOOL(*)(id, SEL, NSData *, id))objc_msgSend)(client, inject, data, endpoint);
                if (!ok) sself->_lastDiagnostic = @"virtual_accessory_input_rejected";
                NCLog([NSString stringWithFormat:@"[virtual] 配件→CA %luB inject=%@: %@",
                      (unsigned long)n, ok ? @"YES" : @"NO", NCHexPrefix(data, 16)]);
            } else {
                sself->_lastDiagnostic = @"virtual_accessory_input_rejected";
                NCLog(@"[virtual] processIncomingData 选择子不可用");
            }
        }
    });
}

// 回环探测：向 ours 写 6 字节，经 CA 原样读回（与 Reloc 一致，1.5s 超时 ×3）。
- (nullable NSError *)runEchoDetection {
    int fd = _probeFD;
    if (fd < 0) {
        return [NSError errorWithDomain:NCVirtualErrorDomain code:12
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_probe_fd"}];
    }
    NSData *packet = [NSData dataWithBytes:NCEchoPacket length:6];
    BOOL ok = NO;
    NCLog(@"[virtual] 回环探测开始（6B 经 CA 原样返回，1.5s×3）");
    for (int attempt = 0; attempt < 3 && !ok; attempt++) {
        // 写 6 字节
        ssize_t sent = 0;
        while (sent < (ssize_t)packet.length) {
            ssize_t n = write(fd, (const uint8_t *)packet.bytes + sent, packet.length - (NSUInteger)sent);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            sent += n;
        }
        if (sent != (ssize_t)packet.length) {
            NCLog([NSString stringWithFormat:@"[virtual] 探测#%d 写失败 sent=%zd errno=%s", attempt + 1, sent, strerror(errno)]);
            break;
        }
        // 读：期待原样 6 字节回环
        uint8_t echo[6];
        NSUInteger got = 0;
        BOOL timed = NO;
        while (got < 6 && !timed) {
            struct pollfd pfd = { .fd = fd, .events = POLLIN };
            int pr = poll(&pfd, 1, 1500);
            if (pr <= 0) { timed = YES; break; }
            ssize_t n = read(fd, echo + got, 6 - got);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { timed = YES; break; }
            got += (NSUInteger)n;
        }
        NSData *echoData = [NSData dataWithBytes:echo length:got];
        NCLog([NSString stringWithFormat:@"[virtual] 探测#%d 回读 %luB%@: %@",
              attempt + 1, (unsigned long)got, timed ? @"（超时）" : @"",
              got ? NCHexPrefix(echoData, 12) : @"-"]);
        if (got == 6 && memcmp(echo, NCEchoPacket, 6) == 0) {
            ok = YES;
        } else if (got > 0) {
            // 非 echo 数据（CA 提前推来的 iAP2 帧）：作为正常 Incoming 交付
            [self emit:NCVirtualEventIncoming detail:_endpointUUID data:echoData];
        }
    }
    if (!ok) {
        NCLog(@"[virtual] 回环探测失败（CA 未回环）");
        return [NSError errorWithDomain:NCVirtualErrorDomain code:13
                               userInfo:@{NSLocalizedDescriptionKey:@"error.virtual.no_detection"}];
    }
    NCLog(@"[virtual] 回环探测成功，链路确认");
    return nil;
}

/// 配件 → iPhone 方向发送：写入 ours，读循环从 theirs 读出后注入 CoreAccessories。
- (BOOL)forwardData:(NSData *)data error:(NSError * _Nullable * _Nullable)error {
    if (_closed) {
        if (error) *error = [NSError errorWithDomain:NCVirtualErrorDomain code:9
                                            userInfo:@{NSLocalizedDescriptionKey:@"transport closed"}];
        return NO;
    }
    // 主路径：写 ours socket（读循环会从 theirs 读出并 processIncomingData 注入）
    NSError *sockErr = nil;
    BOOL sockOK = [_socket writeData:data timeout:2.0 error:&sockErr];
    if (sockOK) { if (error) *error = nil; return YES; }

    // 兜底：直接注入端点（不同固件走不同路径，双保险）
    SEL inject = NSSelectorFromString(@"processIncomingData:forEndpointWithUUID:");
    id client = (__bridge id)_client;
    if (_endpoint && [client respondsToSelector:inject]) {
        BOOL ok = ((BOOL(*)(id, SEL, NSData *, id))objc_msgSend)(client, inject, data, _endpoint);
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
    if (_closed) return;
    _closed = YES;
    id client = (__bridge id)_client;
    SEL destroyEndpoint = NSSelectorFromString(@"destroyEndpointWithUUID:");
    SEL destroyConnection = NSSelectorFromString(@"destroyConnectionWithUUID:");
    if (_endpoint && [client respondsToSelector:destroyEndpoint]) {
        ((BOOL(*)(id, SEL, id))objc_msgSend)(client, destroyEndpoint, _endpoint);
    }
    if (_connection && [client respondsToSelector:destroyConnection]) {
        ((BOOL(*)(id, SEL, id))objc_msgSend)(client, destroyConnection, _connection);
    }
    [_socket close];
    if (_deviceFD >= 0) { close(_deviceFD); _deviceFD = -1; }
    if (_probeFD >= 0) { close(_probeFD); _probeFD = -1; }
    [self emit:NCVirtualEventClosed detail:nil data:nil];
}

@end