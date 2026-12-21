# NightCatKit · 夜猫工具箱

五个 iOS 侧载工具合并为一个 App（iOS 27+，worse_query 逃逸通道适用范围 27.0–27.3b1；Apple 已在 27.3 beta 2 (24C5049d+) 封堵，**机器别升级**）：

| Tab | 功能 | 来源 |
|---|---|---|
| 副卡 | 隐藏副卡信号（状态栏覆盖档案） | 原 HideSecond |
| 提示音 | 微信提示音替换 / 同名覆盖 | 原 WXSound |
| 5G | QPE 免漫游 / 独立5G / VoNR（Carrier Overlay） | 原 QPE5G |
| 去广告 | 开屏广告缓存精准锁死 | 新增，机制逆向自 **Erosion**（GPL-3.0） |
| 定位 | 虚拟定位（硬件 GPS 配件伪装） | 新增，机制逆向自 **Reloc**（dev.reloc.ios） |

- Bundle ID：`com.nightcat.kit`；App Group：`group.com.nightcat.kit`；显示名「夜猫工具箱」。
- 底座：worse_query（逃逸）+ GXEntitlementsReader / GXCacheDirectory / GXCustomizationAccess / GXLaunchServicesDatabase（容器与 csstore 引擎），全部 GPL-3.0，通知名统一为 `NightCat.worse_query.log`，日志统一进 Shared/LogStore。
- 三原工程的 defaults 前缀 `WXSound.*` 已改为 `NightCat.*`（引擎缓存键，改前缀不影响功能）。

## 构建

```bash
scripts/build-ipa.sh          # 产出 build/ipa/NightCatKit_<version>.ipa
```

GitHub Actions（push main / 打 tag）自动出包并发布 Release。IPA 为 ad-hoc 签名并内嵌 App Group entitlements，用 SideStore / AltStore / Feather 重签安装。

## 功能一：开屏广告缓存精准锁死（去广告 Tab）

机制逆向自 Erosion 的 Splash Ad Blocker：

1. **扫描**：csstore 快速映射引擎枚举全机 App 容器 + AppGroup 容器，按特征表命中已知开屏广告目录 / 配置文件（微博、知乎、B站、小红书、美团、点评、京东、淘宝、闲鱼、番茄、高德、百度系、腾讯视频、网易云、QQ音乐、喜马拉雅、虎扑、豆瓣、菜鸟、移动、携程等 50+ 条规则）。
2. **锁死**：目录 → 清空内容 + `chmod 0555` + 写防重建哨兵文件 `.nightcat_adlock`(0444)；配置文件（JSON/Plist 开屏索引）→ 截断 0 字节 + `chmod 0444`；**权限回读校验**（mode mismatch 即报错）。
3. **恢复**：目录 0755 / 文件 0644，删哨兵。
4. **护栏**：已知锁死会触发启动闪退的目标默认「只清空不锁」（可开关）；白名单按 bundleID，左滑加入，「全部锁死」时跳过。

限制（同 Erosion）：只能拦「写入本地缓存」的开屏广告；服务端实时下发 / 内存直载的开屏需配合代理去广告规则。

## 功能二：虚拟定位（定位 Tab）

机制逆向自 Reloc（`dev.reloc.ios` v1.0.7，拆包 + 二进制符号交叉验证）：

1. **虚拟配件**（`NCVirtualTransport.m`）：dlopen 私有框架 **CoreAccessories**，`ACCTransportClient.sharedClient` → `createConnectionWithType:andIdentifier:`（socketpair 传输）→ `createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:` → `publishConnectionWithUUID:`，让 iOS 认为有一个真实配件接入；配件↔手机双向数据走 socketpair（`NCStreamSocket`：poll 超时读写）。
2. **iAP2 链路**（`NCIAP2Wire.m` + `IAP2Link.swift`）：链路层按 Apple 公开 iAP2 规范实现（`FF FA` 同步字 + 长度 + 8 位补数校验和；会话包 session/control/seq/ack；控制会话 SYN→SYNACK→ACK）→ Identify（名称 NightCat GPS）→ MFi 认证挑战 → 定位包会话。
3. **MFi 认证**（`MFiSigner.swift`）：手写 ASN.1 DER 解析（同 Reloc 的 RLASN1DER 思路）——`MFi/certificate.p7b`（PKCS#7 SignedData → leaf 证书）+ `MFi/identity.pk8`（PKCS#8 → SecKey 私钥），对挑战做 ECDSA-P256/SHA256 签名（Security.framework）。证书文件逐字取自 Reloc.app。
4. **定位注入**（`NMEA.swift` / `LocationStore.swift`）：合成 GGA/RMC/GSA/GSV/VTG NMEA 帧按间隔发给 locationd；系统把定位标记为 `isProducedByAccessory`（硬件 GPS），全系统生效。支持定点 / GPX 航线回放（等速插值、循环、航向）、**地图选点 / 地点搜索**（MKLocalSearch，对应 Reloc 的 `LocationSearchCompleter` / `activeMapCoordinate`）、**道路路线规划**（MKDirections 驾车/步行，对应 Reloc 的 `RoadRoutePlanner`）、GCJ-02→WGS-84、微抖动、后台双保活（background location + 运行时合成静音 WAV 循环）、停止后自动请求真实定位刷新缓存。

### ⚠️ 待真机验证（按风险排序）

- **CoreAccessories 选择子签名**：`createConnectionWithType:andIdentifier:` / `createEndpointWithTransportType:andProtocol:andIdentifier:andDataOutHandler:forConnectionWithUUID:publishConnection:` / `publishConnectionWithUUID:` 三个选择子名已从 Reloc 二进制逐字交叉验证一致（`__OBJC_$_INSTANCE_METHODS` 符号）。参数序列仍待真机验证，不同固件 ABI 可能有差异（对应 Reloc 的 `error.virtual.incompatible_abi`）——失败时状态灯会停在「发布虚拟配件…」，看日志里的诊断键。
- **`setTransportType:` 缺口（逆向新发现）**：Reloc 二进制含 `setTransportType:` 选择子，但本移植的 `NCVirtualTransport.m` 未调用。疑似 Reloc 在建立连接后额外设置了传输类型；**待真机验证**：若端点发布成功但链路收不到数据，优先在 `createConnectionWithType:` 之后补 `setTransportType:`（需先确认其接收的是字符串还是枚举，盲调 objc_msgSend 有崩溃风险）。
- **iAP2 消息/参数 ID**：公开规范值 + Reloc 字符串推断，集中在 `IAP2Const`（IAP2Link.swift 顶部）；握手/认证卡住时按日志调整 ID 即可，链路层编解码是自洽的。
- 传输类型 `socketpair` / 协议 `iap2` / 端点标识 `com.nightcat.virtual.gps` 为推断值：Reloc 二进制中**没有**裸 `iap2`/`IAP2` 或 `com.apple.*` 字符串字面量，无法直接印证传输类型/协议实参；Reloc 端点标识为 `dev.reloc.virtual-accessory`（端点标识为 app 私有，本移植用 `com.nightcat.virtual.gps` 不是 bug）。如有需要一并调 `NCVirtualTransport.m` 顶部常量。
- 认证流程依赖 Reloc 包内的 MFi 证书有效性；如设备侧校验加严则此路不通（风险已知）。

## 目录结构

```
NightCatKit/
  Root(入口/TabView)  Shared(底座+LogStore)  Signal(副卡)
  Sound(提示音)  FiveG(5G)  AdLock(去广告)  Location(定位, MFi/)
scripts/build-ipa.sh   .github/workflows/build.yml
```

## 许可

GPL-3.0（底座 Facet / Erosion / GestaltX / worse_query 均为 GPL-3.0，本项目继承）。
