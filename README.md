# NinebotDash X（重构版）

在 NinebotDash v1.3.1 基础上重构的九号 5 寸仪表投屏 App，本版本解决两个核心需求：

## 本版本与原版差异

### 1. 新增蚂蚁 ANT BMS 实时电池数据（原只有小哈）

- 设置 → 电池与 BMS，开启「读取并显示 ANT BMS」，扫描并**明确选择**自己的 ANT 设备（不按信号自动猜）。
- 通过 `FFE0` 服务 / `FFE1` 收发特征订阅实时帧，每秒发送只读查询 `7E A1 01 00 00 F5 58 62 AA 55`。
- 显示：电量、总压、电流（带充放电符号）、实时功率、最高温度、MOS 温度、单体压差、容量/剩余容量、告警状态。
- 仪表主画面直接吃 ANT 数据：功率条、电压、温度、压差全部进 6 项遥测；电量来源优先级 **ANT BMS > 小哈广播 > 无（显示 --）**。
- 严格只读：绝不写入电池配置，不发送充放电/均衡/保护控制命令；超过 5 秒无有效数据自动判定失联重连。
- 协议移植自 [carwithin](https://github.com/ZaNgVVB/carwithin)（帧结构/CRC 校验自 maibms，MIT）。

### 2. 移植 carwithin 的车辆连接逻辑（不再依赖九号出行开投屏）

- **首次配对（仅需一次）**：车辆通电，打开「车辆配对」→ 扫描附近车辆 → 选中 → 建立本机配对 → **等 5–8 秒提示「车机已就绪」后再短按车上 P 键**确认。
- 之后每次使用：直接点「启动仪表投屏」，App 自动通过 BLE 完成 V2 认证（AES-CCM 会话密钥存在本机钥匙串），向仪表发送 `0x71` 导航开启指令，仪表自动进入投屏导航模式——**全程不需要打开九号出行 App**。
- 停止投屏时自动发送 `0x71` 停止导航并断开车辆连接；仪表主动退出导航时不会反复重开。
- 若九号出行连过蓝牙导致认证失败：一键重新配对（按 P 键）即可恢复，无需删除重扫。
- 未配对车辆时退回原版行为：假定已通过九号出行手动开启投屏，直接 UDP 推流。

### 3. 保留/重建的原版能力

- UDP 5012/5013 H.264 投屏管线（与原版/carwithin 同协议）：心跳、RTT 统计、仪表丢包报告、BYE 停止信号、关键帧 SPS/PPS 注入。
- 848×480 原生渲染，GPS + 50Hz IMU 惯导融合测速，4 套主题（运动仪表 / 超维引擎 / 极简高亮 / 赛道遥测）。
- 小哈锂电 `HBB...SOC0XX` 广播扫描保留，与 ANT BMS 并存（ANT 优先）。
- 后台模式：location + bluetooth-central + audio，锁屏放兜里持续推流。

## 已知差异（与原版 v1.3.1 对比）

| 功能 | 状态 |
|---|---|
| V3 离线凭证实车车速/电机功率 | **未移植**：原版逆向后实现较复杂，本版车速以 GPS+IMU 为主；ANT BMS 用户的功率/电量/电压反而更精准 |
| 六主题中的流萤 Live2D / 宝马 / 霓虹 | 未重绘，当前 4 套主题可运行，主题框架可扩展 |
| HTTP 预览服务器 | 未移植 |
| 电压模拟电量/铅酸曲线 | 未移植（ANT BMS 电压为真实值） |

## 构建 IPA

本仓库不包含签名证书，构建产物为**未签名 IPA**，用 TrollStore / Sideloadly / AltStore / 爱思助手 签名安装（iOS 16+）。

### 方式 A：GitHub Actions（推荐，无需 Mac）

1. Fork 本仓库，进入 Actions 页启用 workflow。
2. 手动触发 **Build unsigned IPA**，等待完成后在 Artifacts 下载 `NinebotDashX-2.0.0-unsigned.ipa`。

### 方式 B：本地 Xcode

```sh
xcodebuild -project NinebotDashX.xcodeproj -scheme NinebotDashX \
  -configuration Release -sdk iphoneos -arch arm64 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build
# 产物在 DerivedData/.../Release-iphoneos/NinebotDashX.app
# mkdir Payload && cp -r 该app Payload/ && zip -r unsigned.ipa Payload
```

## 使用方法

1. **首次**：车辆通电 → App「车辆配对」→ 扫描选中车辆 → 建立本机配对 → 等震动提示「车机已就绪」→ 短按车上 P 键 → 在已配对列表勾选车辆。
2. **ANT BMS**：电池与 BMS → 开启 → 扫描并选中自己的 ANT 设备绑定。
3. **日常**：iPhone 连上仪表 Wi-Fi（首次配对后导航会自动带出）→ 点「启动仪表投屏」→ 完事。锁屏揣兜即可。
4. 若使用未配对模式：先在九号出行手动开启仪表投屏，再回 App 直接启动。

## 排错

- **画面上下颠倒**：注释 `DashboardRenderer.swift` `render()` 中的 `ctx.translateBy`/`ctx.scaleBy` 两行重建。
- **一直「等待九号仪表回应」**：确认 iPhone 已连仪表 Wi-Fi、仪表 IP 正确（默认 192.168.1.1）、无其他投屏 App 占用 UDP 5012/5013。
- **配对认证失败**：九号出行必须从后台彻底划掉；仍失败用「一键重新配对（按 P 键）」。
- **ANT BMS 无数据**：确认是蚂蚁保护板（蓝牙名通常以 ANT 开头），退出其他 BMS App。

## 许可与致谢

- 车辆 BLE 连接/配对/加密与 ANT BMS 读取移植自 [carwithin](https://github.com/ZaNgVVB/carwithin)（AGPL-3.0-only；ANT 帧解析源自 maibms，MIT）。
- 九号 UDP 投屏协议适配自 xmz28/ninebot_pro。
- 本项目按 AGPL-3.0-only 分发；请保留原许可与致谢。
