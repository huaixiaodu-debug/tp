<div align="center">
  <img src="assets/app-icon.png" alt="NinebotDash Icon" width="112" />
  <h1>NinebotDash</h1>
  <p><strong>九号全彩仪表跨平台开源自定义投屏工具（iOS · Android · macOS）</strong></p>

  <p>
    <a href="https://github.com/zyfzsi/NinebotDash/stargazers">
      <img src="https://img.shields.io/github/stars/zyfzsi/NinebotDash?style=flat-square&logo=github&label=Stars&color=f59e0b" alt="GitHub Stars" />
    </a>
    <a href="https://github.com/zyfzsi/NinebotDash/actions/workflows/build-ios-ipa.yml">
      <img src="https://github.com/zyfzsi/NinebotDash/actions/workflows/build-ios-ipa.yml/badge.svg" alt="Build iOS IPA &amp; Android APK" />
    </a>
    <a href="https://github.com/zyfzsi/NinebotDash/releases/latest">
      <img src="https://img.shields.io/github/v/release/zyfzsi/NinebotDash?label=Latest%20Release&color=0ea5e9&style=flat-square" alt="Latest Release" />
    </a>
    <a href="#fluxcluster-流光座舱引擎">
      <img src="https://img.shields.io/badge/Engine-FluxCluster%20HMI-8b5cf6?style=flat-square" alt="FluxCluster HMI Engine" />
    </a>
    <img src="https://img.shields.io/badge/iOS-16.0%2B%20(IPA)-10b981?style=flat-square" alt="iOS 16.0+" />
    <img src="https://img.shields.io/badge/Android-8.0%2B%20(APK)-3ddc84?style=flat-square" alt="Android 8.0+" />
    <img src="https://img.shields.io/badge/BLE-Read--Only%20V2-38bdf8?style=flat-square" alt="BLE Read-Only V2" />
    <a href="LICENSE">
      <img src="https://img.shields.io/badge/License-GPL--3.0-22c55e?style=flat-square" alt="License: GPL-3.0" />
    </a>
    <a href="#作者与交流">
      <img src="https://img.shields.io/badge/Author-%40Fancy-111827?style=flat-square" alt="Author @Fancy" />
    </a>
  </p>

  <p>
    <a href="https://pan.quark.cn/s/2739c601a8be">
      <img src="https://img.shields.io/badge/%E5%9B%BD%E5%86%85%E9%AB%98%E9%80%9F%E4%B8%8B%E8%BD%BD-%E5%A4%B8%E5%85%8B%E7%BD%91%E7%9B%98%20(IPA%20%2F%20APK)-ff6b00?style=for-the-badge" alt="国内高速下载：夸克网盘 (IPA / APK)" />
    </a>
    &nbsp;
    <a href="https://github.com/zyfzsi/NinebotDash/releases/latest">
      <img src="https://img.shields.io/badge/GitHub%20Releases-%E5%AE%98%E6%96%B9%E4%B8%8B%E8%BD%BD%20(IPA%20%2F%20APK)-0ea5e9?style=for-the-badge&logo=github" alt="GitHub Releases 官方下载 (IPA / APK)" />
    </a>
  </p>

  <p>
    <a href="https://pan.quark.cn/s/2739c601a8be"><strong>夸克网盘直下 (国内高速)</strong></a>
    ·
    <a href="https://github.com/zyfzsi/NinebotDash/releases/latest"><strong>GitHub 下载 (IPA / APK)</strong></a>
    ·
    <a href="#fluxcluster-流光座舱引擎">座舱引擎</a>
    ·
    <a href="#内置主题">内置主题</a>
    ·
    <a href="docs/CONTRIBUTING_THEMES.md">社区主题投稿</a>
    ·
    <a href="#快速上手">快速上手</a>
    ·
    <a href="#高德骑行导航">高德骑行导航</a>
    ·
    <a href="#离线蓝牙与电量配置">蓝牙与电量</a>
    ·
    <a href="#本地编译与预览">源码编译</a>
    ·
    <a href="#常见问题">常见问题</a>
    ·
    <a href="#支持与请喝咖啡">请喝咖啡 ☕</a>
    ·
    <a href="https://github.com/zyfzsi/NinebotDash/issues">反馈问题</a>
  </p>
</div>

> [!TIP]
> **安装包直达下载（iOS IPA / Android APK，完全免费开源）**
> - **国内高速下载（夸克网盘，无法下载 GitHub 时推荐）**：👉 **[https://pan.quark.cn/s/2739c601a8be](https://pan.quark.cn/s/2739c601a8be)**
> - **GitHub 官方发布源**：[GitHub Releases 最新版本](https://github.com/zyfzsi/NinebotDash/releases/latest)

---

## 简介

**NinebotDash** 是面向九号智能全彩 TFT 仪表（主力支持 5 寸 `848×480`，实验性支持 4.3 寸与 7 寸）及 **极核（ZEEHO）6.2 寸 / AE3 5 寸 TFT 仪表（实验性支持，最高 `60 FPS`）** 的开源仪表盘投屏工具，包含 **iOS App**、**Android App** 以及 **macOS 本地预览与直推命令行工具**。底层搭载自研的 **FluxCluster（流光座舱引擎）**，双端均采用原生系统图形与硬编框架直绘推流，无 WebView 或第三方业务依赖，手机连接仪表热点（Android 支持 Wi-Fi Direct 直连）即可将低延迟车机级仪表实时投屏至车机屏幕。

### 两种数据模式

- **仅手机测速（免蓝牙凭证）**：安装后即可直接投屏，通过手机 **GPS + 50 Hz 六轴惯导（航向对齐与延迟补偿）** 提供车速、纵向 G 值、极速、均速、里程与骑行时长；若车辆使用小哈锂电或蓝牙智能 BMS / 计量模块，无需九号蓝牙凭证即可直接读取实时电量。
- **离线蓝牙实车遥测（可选）**：在车旁配对并保存本机凭证，或导入已有离线凭证后，即可离线直连车辆蓝牙读取 **实车车速、实时电机功率 / 动能回收（整瓦 W）、原厂前后胎压与胎温（bar / °C）、电量 / 电压、双模式剩余续航（标准 / 精准）以及 Gen2 原车单次里程与运行时长**；内置实车无效哨兵值过滤与无胎压传感器车型自动退避冷却，支持系统已连蓝牙设备复用，蓝牙断开时自动回退至 GPS 测速。

### 主要特性

- **双端一致与单文件主题注册**：仪表主题以 Swift（`DashCanvas`）为单一真源，支持单文件 `@ninebot-theme` 声明式零样板自动注册，经 `Tools/sync_themes.py` 自动同步生成 Android Kotlin 与 Xcode 工程索引，保证双端 11 套主题渲染一致；支持锁屏后台持续推流与非投屏状态休眠；内置静默版本检查（仅提示前往 Releases 手动下载，离线静默跳过）。
- **全主题可插拔高德骑行导航**：配置个人免费高德「Web服务」Key 后，**全部 11 套内置主题**均原生支持高德导航视口动态热插拔与无框暗角融合（支持电动车 / 自行车路线规划、偏航重算、路口转向提示与暗黑街景底图），并提供适合 4.3 寸小屏或强光环境的 **简易导航模式**（纯黑背景大号转向箭头、转向距离与剩余里程）；投屏走仪表 Wi-Fi、导航走手机蜂窝数据，纯视觉显示不打断音频。
- **跨车型响应式座舱与多尺寸联动**：主力支持 **九号 5 寸屏（`848×480` H.264/UDP）**，实验性支持 **九号 4.3 寸（`480×272` JPEG/UDP）**、**九号 7 寸（`1024×600` H.264/KCP）** 以及 **极核 6.2 寸（`1024×480` / AE6 `1024×484` / 高分 `2048×968`）与极核 AE3 5 寸（`1600×770` 原生渲染，PXC/TCP 自动发现，支持 Full-Range 黑场优化、等比视口与独立 `60 FPS` 选项）**；全部主题遵循无框车机座舱 HMI 架构（[设计规范 v3.2](docs/DASHBOARD_DESIGN_SPEC.md)），可根据不同尺寸及原生状态栏/悬浮窗位置自动重排安全区与导航镜像；支持仪表网段识别、Wi-Fi 自动联动、可选实验性 **BLE 投屏开屏（`0x23:0x71` 白名单）** 与热开关机重连。
- **低延迟与链路保护**：默认 `15 FPS` 低延迟档位，内置 `5013` 心跳积压排空、动态关键帧画质保护与静止低帧保活；支持端口占用检测、防抢屏保活以及 Android Wi-Fi Direct 蓝牙 MAC 同号段核验与断线重连。
- **多来源电量与原厂胎压优显**：支持原厂电量、蓝牙智能 BMS / 计量模块直连、无库仑计车型 **48V / 60V / 72V 实时电压 + 容量估算** 以及 **小哈锂电 BLE 广播读取**（支持绑定防串台与锁屏保持）；连入带原厂胎压车型（`0x04:0x8A`）时，全量主题优先以紧凑无框副状态栏呈现前后胎压与胎温并支持高低压/高温异常告警变色，无胎压车型自动零像素折叠不留空白。
- **动态功率 / 纵向 G 同组件切换与界面避让**：蓝牙获取功率时（支持九号车机、外置控制器与蓝牙 BMS 三路），实时功率以整瓦（`W`）显示，输出/回收量程上限随本次骑行实测最高功率自动浮动（输出 `500 W` 起步至 `20 kW+`，回收 `200 W` 起步，行程「清零」重置）并带分级变色与峰值保持标记；纯 GPS 模式无功率源时同组件自动切换为纵向加减速 `±G` 显示，严格避让九号顶部原生状态栏与右上角悬浮卡片。
- **本地配对与只读遥测**：车主在手机端选择车辆并按车上 **P 键**确认配对后，凭证仅加密保存在本机（iOS Keychain / Android Keystore），不上传网络；日常遥测仅读取车辆数据，绝不发送任何改车、锁车、控车指令。配对成功后会自动开启「投屏时自动开启仪表画面」，可在蓝牙设置中关闭。

---

## FluxCluster 流光座舱引擎

NinebotDash 并未采用高内存占用的 WebView / HTML5 套壳方案，而是专为两轮车全彩 TFT 仪表打造了跨平台响应式座舱渲染引擎 —— **FluxCluster（流光座舱引擎）**。它以车规级无框 HMI 为准则，将**跨端编译同步**、**异形避让几何求解**与**硬件编码推流**融为一体：

```mermaid
flowchart LR
    A["单文件 Swift 主题 (@ninebot-theme + DashCanvas)"] --> B["sync_themes.py 零样板注册与自动转译"]
    B --> C["iOS / macOS (CoreGraphics + VideoToolbox)"]
    B --> D["Android (原生 Canvas + MediaCodec)"]
    E["多源遥测仲裁 (BLE / BMS / 远驱 / GPS+IMU)"] --> F["ReactiveLayout 异形避让与热插拔求解器"]
    F --> C
    F --> D
```

- **Swift 单一真源 · 双端原生硬件直绘（Zero-WebView）**：一套 `DashCanvas` 矢量绘图代码同时驱动 iOS `CoreGraphics` 与经语法树自动转译的 Android 原生 `Canvas`，渲染像素缓冲区直通系统硬件编码器，无浏览器内核开销，锁屏后台推流轻量省电。
- **单文件 `@ninebot-theme` 零样板扩展**：开发者新建一套双端主题仅需在 `Sources/NinebotDashCore/Themes/`（社区投稿放 `Themes/Community/`）下放置单个 `.swift` 文件并声明头部注释，`Tools/sync_themes.py` 即可自动生成双端主题枚举、渲染分发器、本地预览台按钮与 Xcode 工程索引，无需手动改动任何业务胶水代码：
  ```swift
  // @ninebot-theme
  // id: motosport
  // tier: official
  // order: 40
  // name: Moto Sport
  // shortTag: 机车 TFT 运动
  // subtitle: 机车运动 TFT · 172pt 主车速 · 动态能量梯尺
  // description: 机车全彩 TFT 座舱风格：高挑斜体超大车速搭配三色渐升速度带与 20 段锥形功率/G 值量程弧。
  // author: @Fancy
  // authorUrl: https://github.com/zyfzsi
  // appearance: dark
  // brands: all
  // screens: all
  // entry: drawMotoSportTheme
  // reactive: true
  // navigation: true
  // mapBackdrop: true
  ```
- **跨车型异形避让响应式拓扑（Keepout-Aware Reactive Layout）**：内置 `ReactiveLayout` 几何求解器，针对九号 5 寸（`848×480`）、4.3 寸（`480×272`）、7 寸（`1024×600`）、极核 6.2 寸（`1024×480` 等比矢量视口）以及不同车型原生状态栏与悬浮卡片遮挡区（右上悬浮 vs 左上停靠），自动重算安全视口、自动镜像翻转导航区并按比例缩放字号与表盘。
- **组件级热插拔与零像素折叠（Hot-Pluggable Widgets）**：全量主题共享高德无框暗角导航视口（`NavViewportWidget`）、紧凑胎压胎温副状态条与 `W ↔ ±G` 自适应双模量程表——发起导航时自动收起次要装饰区腾出视野；未配备原厂胎压传感器的车型自动零像素折叠，绝不留下空框或无效占位符。
- **纯正无框车机座舱美学（Spec v3.2 Frameless Cluster）**：严格遵循 [仪表盘设计规范 v3.2](docs/DASHBOARD_DESIGN_SPEC.md)，全面摒弃网页式圆角卡片边框与毛玻璃容器，所有数字、发光刻度弧与导航底图直接生长在纯粹座舱底色之上，并由自动化像素级避让检测（0 像素越界）与零卡片边框单元测试全程守卫。

---

## 内置主题

基于 **FluxCluster 流光座舱引擎** 构建，支持在 App 内实时切换；全部 14 套主题均采用无框车机座舱 UI（Spec v3.3），原生支持 **可插拔高德导航视口**、**紧凑胎压胎温优显**、**功率 `W` ↔ 纵向 `±G` 同组件切换** 以及 `60 / 80 / 100 / 120 km/h` 最高刻度调节，由作者 [@Fancy](https://github.com/zyfzsi) 制作并内置于 NinebotDash：

| 主题 | 预览 | 简介 | 作者 / 来源 |
| :--- | :---: | :--- | :--- |
| **1. 全屏地图**<br>`puremap` | <img src="assets/puremap.jpg" alt="全屏地图" width="220" /> | 纯粹原色全屏地图动态主题：以高德日间浅色街景铺满整块屏幕基底（日常巡航与骑行导航全程实时跟随航向），左上主车速位常驻高反差大号时速，左中与左下方无框排布路口转向指引、整瓦功率/纵向 G 值、原厂胎压与电量里程，中央与右侧视野完整留给街道与骑行路线。更多视图：[高功率态](assets/puremap-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **2. 极光弦澜**<br>`aurorachord` | <img src="assets/aurorachord.jpg" alt="极光弦澜" width="220" /> | 极简全动态丝绸天际座舱：两层柔滑流光帷幕与极夜呼吸天光在全屏无界漫游，留出纯粹深邃的读数视野；超大号雕塑车速配随速展开的天际光翼，中部以单峰潮汐光脊一体呈现整瓦功率与纵向 G 值。更多视图：[高功率态](assets/aurorachord-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **3. 钛曜巨盘**<br>`apex` | <img src="assets/apex.jpg" alt="钛曜巨盘" width="220" /> | 克制原厂风巨型单表盘座舱：纯白与钛灰单色主视觉搭配高区朱红警示，超大座拱主车速盘占据大幅视野，右翼集成时间与线性刀锋功率/纵向 G 共用推进槽，底部单轴无框呈现紧凑胎压、内联电量条与单次里程，支持导航视口热插拔让位。更多视图：[高功率态](assets/apex-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **4. 曲速穿梭**<br>`warp` | <img src="assets/warp.jpg" alt="曲速穿梭" width="220" /> | 动态科幻穿梭风格：3D 透视八角曲速隧道、56 道随速拉长星流光束、跑道脉冲与轻微转向视差，居中大车速搭配双侧速度瞄准弧及宽幅等离子功率/G 值共用推进带（支持可插拔导航视口、待机柔顺漂移与红线/回收色域联动）。更多视图：[高功率态](assets/warp-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **5. 战机导航**<br>`navhud` | <img src="assets/navhud.jpg" alt="战机导航" width="220" /> | 战机平视座舱风格：无框暗角融合导航视口（未开启导航时展示巡航电子罗盘与航向），居中大字车速搭配双侧标尺与底部双向功率/G 值推进带，可切换简易大箭头导航模式。更多视图：[简易导航](assets/navhud-simple.jpg) · [高功率态](assets/navhud-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **6. 超跑座舱**<br>`cockpit` | <img src="assets/cockpit.jpg" alt="超跑座舱" width="220" /> | 双表盘金属座舱风格：居中指针车速大表盘配红区刻度，左上为功率/纵向 G 共用副圆表，搭配无框对称遥测读数、紧凑胎压条与可插拔导航视口。更多视图：[高功率态](assets/cockpit-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **7. 动能竞速**<br>`kinetik` | <img src="assets/kinetik.jpg" alt="动能竞速" width="220" /> | 红白居中功率圆环风格：中间开放式圆环展示实时整瓦功率输出与左下动能回收（无功率时同环切为纵向 G 值），搭配底部无框能量条、右侧遥测读数与可插拔导航视口。更多视图：[高功率态](assets/kinetik-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **8. 锋线竞速**<br>`blade` | <img src="assets/blade.jpg" alt="锋线竞速" width="220" /> | 橙黑折线功率条风格：斜体大字车速搭配折线形功率/纵向 G 推进带与回收槽，右侧无框展示实时功率、峰值与骑行统计，支持导航视口动态让位。更多视图：[高功率态](assets/blade-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **9. 超维引擎**<br>`hyper` | <img src="assets/hyper.jpg" alt="超维引擎" width="220" /> | 超维环形仪表风格：分段式圆形速度环、随里程旋转的装饰外环与功率/纵向 G 能量弧，支持导航接入时自动平移主环。更多视图：[高功率态](assets/hyper-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **10. Moto Sport**<br>`motosport` | <img src="assets/motosport.jpg" alt="Moto Sport" width="220" /> | 机车全彩 TFT 座舱：高挑斜体大车速搭配经典弧形拐角三色渐升速度带、20 段锥形功率/纵向 G 量程弧，左侧配备可随导航热插拔动态折叠的 9 阶斜切电量阶梯柱与紧凑胎压栏。更多视图：[高功率态](assets/motosport-redline.jpg) | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **11. 运动霓虹**<br>`cyber` | <img src="assets/cyber.jpg" alt="运动霓虹" width="220" /> | 赛博霓虹车机风格：青紫双色霓虹速度环与高对比度车速，搭配无框遥测读数、紧凑胎压状态与功率/纵向 G 圆表，适合夜间骑行。 | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **12. 赛道遥测**<br>`track` | <img src="assets/track.jpg" alt="赛道遥测" width="220" /> | 赛道遥测横条风格：顶部全宽分段式速度/红线负荷灯带，搭配大字号车速、双向功率/纵向 G 计量条与无框遥测分区。 | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **13. 极简高亮**<br>`daylight` | <img src="assets/daylight.jpg" alt="极简高亮" width="220" /> | 白底黑字日间高反差风格：纯白底色配粗黑大号车速、高对比度刻度条与深色紧凑胎压/电量读数，适合正午强光阅读。 | 作者：[@Fancy](https://github.com/zyfzsi)<br>来源：NinebotDash |
| **14. 超跑自检座舱**<br>`redline_sweep` | — | 基于超跑座舱：新增开机自检扫表（指针扫满回落 + SYSTEM CHECK）、功率涌冲换挡扫光 + SHIFT 提示、加速径向速度线，保留原双表盘金属座舱与导航视口。 | 作者：[@huaixiaodu-debug](https://github.com/huaixiaodu-debug)<br>来源：NinebotDash 定制 |

### 社区主题与投稿共创

NinebotDash 已在 iOS / Android 双端内置独立的 **「仪表主题画廊」**（支持按 `官方 / 社区` 分类浏览、在线切换实车功率 / 仅手机测速 / 高德导航及多尺寸屏幕预览、查看完整简介与适配品牌/尺寸标签，并展示创作者署名与 GitHub 主页）。

> 下表按 PR 合入先后顺序收录（新投稿统一追加至表尾，无需调整已有主题顺序）；App 内「主题画廊」展示顺序由维护者统一编排。

| 社区主题 | 预览 | 简介 | 作者 |
| :--- | :---: | :--- | :--- |
| **1. 月球**<br>`moon` | <img src="assets/community/moon/preview.jpg" alt="月球" width="220" /> | 纯矢量月面居中承载大车速，月面光环随实时负荷冷蓝 / 暖橙红 / 回收绿联动，左侧弧线同步指示驱动与动能回收；下方整瓦功率 / 纵向 G 共用读数，底部无框排布胎压、时间、里程、电量与续航，支持导航让位。 | [@shaun071212-cell](https://github.com/shaun071212-cell) |
| **2. 光点**<br>`lightdots` | <img src="assets/community/lightdots/preview.jpg" alt="光点" width="220" /> | 纯黑点阵画布配居中金色光点环，以 0.32 秒恒定节拍向外扩散光波脉冲（静止显示 `READY`，起步切为大车速），避让区与底部指标边缘柔和渐隐；下方整瓦功率 / 纵向 G 共用读数，支持全尺寸屏幕与导航热插拔。 | [@shaun071212-cell](https://github.com/shaun071212-cell) |
| **3. 掌上街机**<br>`pocketarcade` | <img src="assets/community/pocketarcade/preview.jpg" alt="掌上街机" width="220" /> | 橙色街机显示点阵车速，像素骑手上方显示功率或纵向 G。开启导航后骑手让位给路线，底栏保留本次极速和时钟。 | [cixiangtao](https://github.com/cixiangtao) |
| **4. 投币乐园**<br>`coinop` | <img src="assets/community/coinop/preview.jpg" alt="投币乐园" width="220" /> | 紫色棋盘上的红橙像素街机显示车速，机台底沿显示实时功率或纵向 G 值。左右计分区保留本次极速和时间，导航在侧面展开。 | [cixiangtao](https://github.com/cixiangtao) |
| **5. 风切线**<br>`windline` | <img src="assets/community/windline/preview.jpg" alt="风切线" width="220" /> | 骑手和弯线赛道围绕中央大字时速，双向负载条显示电机功率或纵向 G 值。下方并排显示本次极速、当前时间和单程里程，导航开启时替换骑手。 | [cixiangtao](https://github.com/cixiangtao) |
| **6. 星轨邮局**<br>`orbitalpost` | <img src="assets/community/orbitalpost/preview.jpg" alt="星轨邮局" width="220" /> | 星兔邮差与月牙刻度环绕中央时速，深蓝夜空贯穿盘面。左下显示时钟，右侧列出本次极速与单程，导航开启时替换星兔。 | [cixiangtao](https://github.com/cixiangtao) |

欢迎开发者与设计爱好者通过 GitHub PR 为 NinebotDash 创作自定义仪表盘！审核合并后将随下一个正式版双端同步发布：

- **开发与投稿全流程**：👉 **[社区主题开发与投稿指南（CONTRIBUTING_THEMES.md）](docs/CONTRIBUTING_THEMES.md)**
- **车机 UI 人因与避让规范**：👉 **[仪表盘设计规范 v3.2（DASHBOARD_DESIGN_SPEC.md）](docs/DASHBOARD_DESIGN_SPEC.md)**

---

## 快速上手

> 仅使用仪表投屏与手机测速时，**无需配置蓝牙凭证或高德 Key**。

### 1. 安装应用

选择任意渠道下载对应安装包（双渠道同步更新）：

- **国内高速下载（夸克网盘，推荐）**：👉 **[https://pan.quark.cn/s/2739c601a8be](https://pan.quark.cn/s/2739c601a8be)**
- **GitHub 官方源**：前往 [Releases 页面](https://github.com/zyfzsi/NinebotDash/releases/latest) 下载

安装说明：

- **iOS（16.0+）**：下载 `NinebotDash-*-unsigned.ipa`（Bundle ID：`com.zyfzsi.ninebotdash`）。
  - 已安装 **TrollStore**：分享并通过 TrollStore 直接安装。
  - 未越狱设备：使用 [Sideloadly](https://sideloadly.io/) / AltStore / SideStore / 爱思助手签名安装；首次打开前在 **设置 → 通用 → VPN 与设备管理** 中信任证书（免费 Apple ID 签名每 7 天需续签）。
- **Android / 鸿蒙（Android 8.0+）**：下载 `NinebotDash-Android-*-release.apk` 直接安装（允许安装未知来源应用，同包名支持覆盖升级）。

### 2. 授予权限

首次打开 NinebotDash 时，按提示授予以下权限：
- **定位权限**：建议选择「始终允许」，避免锁屏后测速中断。
- **本地网络 / 附近设备（Wi-Fi 与蓝牙）**：用于仪表投屏通信及读取蓝牙遥测 / 小哈锂电广播。
- **运动与健身 / 通知权限**：用于惯导速度融合与后台前台服务保活。

> App 默认关闭「模拟骑行模式」。若需在离线状态下预览主题动态效果，可在设置中临时开启，上车前关闭即可。

### 3. 连接并开始投屏

1. **连接仪表网络**：
   - **九号车型**：在车机（或官方「九号出行」）开启仪表投屏并连接仪表热点（Android 可在 App 内使用 **Wi-Fi Direct** 直连）。
   - **极核 6.2 寸（实验性）**：手机自动连接极核仪表 Wi-Fi 后即可直接发起投屏，App 会自动扫描当前 Wi-Fi 子网的 `TCP 10930` 发现仪表 IP（并记住上次成功地址），无需手动改 IP。
2. **关闭官方 App 后台**：从手机多任务后台彻底划掉「九号出行」或「极核」官方 App。官方 App 在后台驻留会占用仪表端口（九号 UDP `5012/5013`、极核 TCP `10922/10710/10920`）和蓝牙连接，导致无法连上、画面延迟或断线（若未关闭，NinebotDash 顶部会显示端口占用提示并支持一键重连/抢回端口）。
3. **开始推流**：回到 NinebotDash，确认仪表尺寸（默认九号 5 寸，可在设置中切换九号 4.3 寸 / 7 寸或极核 6.2 寸；选中极核 6.2 寸后帧率栏会额外开放 `60 FPS` 选项）与主题，点击 **「开始投屏」**。看到状态变为已连接推流后即可锁屏骑行。

---

## 高德骑行导航

> 可选功能。不配置高德 Key 仍可正常使用全部 11 套主题（含「战机导航」巡航视图）。

1. **申请高德 Key**：登录 [高德开放平台控制台](https://console.amap.com/dev/key/app) 完成个人实名认证 → 创建应用 → 添加 Key，**服务平台选择「Web服务」**（个人免费额度可满足日常骑行）。
   > 注意：请勿选择「Web端(JS API)」「iOS平台」或「Android平台」；创建「Web服务」Key 时 IP 白名单留空即可，无需配置数字签名或安全密钥。
2. **保存并校验**：在 NinebotDash 首页点击 **「高德骑行导航」**（或在设置页进入），粘贴 Key 并点击 **「保存并验证 Key」**。
3. **发起导航**：选择 **电动车** 或 **自行车** 模式，搜索目的地即可在**当前任意主题**内动态嵌入导航视口（支持随时切换全部 11 套主题，纯视觉引导不打断音乐或通话）。若使用 4.3 寸小屏或偏好大字显示，可在「路线与显示偏好」中开启 **「简易导航模式」**。

> 隐私说明：高德 Key 仅加密保存在本机，仅在请求高德搜索、路径规划、静态底图与天气接口时发送至高德，不上传其他服务器，也不写入诊断日志。
>
> 下雨天气提醒（设置 →「下雨天气提醒」，默认开启）：已保存高德 Key 时，App 每 15 分钟把当前位置（GCJ-02 坐标）发给高德逆地理接口换取区县编码，再用区县编码查询实况与当日预报；同一区县内只发区县编码，骑出约 3 km 才重新发送位置。关闭开关后不再发起任何天气请求。

---

## 离线蓝牙与电量配置

> 可选功能。不配置蓝牙凭证仍可正常使用 GPS+IMU 投屏、蓝牙 BMS / 计量模块与小哈锂电广播。  
> 读取实车车速、功率、电量和续航时，可在车旁配对，也可导入自己已有的离线凭证。

### 1. 一键配对九号车辆（iOS / Android）

1. 给车辆通电，靠近车头，并从多任务后台彻底划掉官方「九号出行」以释放蓝牙连接。
2. 在首页「九号车辆蓝牙」点击 **配对** 并选中自己的车辆（已配对用户也可从蓝牙设置页进入「扫描并一键配对九号车辆」）。
3. 等手机提示 **「车机已就绪」**（伴随震动提示）后再短按一次车上的 **P 键**。校验并写入本机安全存储（iOS 钥匙串 / Android Keystore）成功后，App 会自动开启「投屏时自动开启仪表画面」并建立蓝牙连接。
4. 后续使用可直接点击 **连接**（或开启仪表 Wi-Fi / Wi-Fi Direct 自动联动）。若切回官方「九号出行」后连接失效，可在蓝牙设置页点击「一键重新配对当前车辆」恢复。

已有本车离线凭证的用户，也可在「九号车辆蓝牙 → 手动离线凭证」中扫描或填写车辆 SN，粘贴 32 位 / 64 位十六进制凭证并保存。连接时优先尝试手动离线凭证，未通过时自动回退尝试本机配对密钥。

**车型预设、续航模式与联动**：主流电动二轮车保持默认预设即可（GT3 / G3 / ZT3 等滑板车可在车型预设中切换），并可按需切换 **剩余续航模式**（标准预估 `0x25` / 动态精准 `0xAF`）；连接后会自动按车型支持情况读取原厂前后胎压胎温（`0x04:0x8A`）及 Gen2 原车单次里程与运行时长（`0x01:0xB9` / `0xBA`）。首次连接成功后自动记住设备免扫描直连，可按需开启「检测到仪表 Wi-Fi 自动连蓝牙并投屏」及实验性「蓝牙直启开屏」。

### 2. 电量显示方案

- **蓝牙智能 BMS / 计量模块（推荐改装锂电使用）**：在 **「电量设置」** 中开启 **蓝牙 BMS / 计量模块直连**（独立蓝牙通道，可与九号车机及远驱控制器同时在线、锁屏持续刷新，全程严格只读）。支持 **自动识别** 以及 **极空 JK（24S / 32S）**、**嘉佰达 / 小象 JBD（含 LLT / Overkill）**、**蚂蚁 ANT（新旧双代协议）**、**达锂 / 百衡 Daly（Modbus `0xD2`/`0x81` 与经典 `0xA5`）**、**天邦达 TianPower**、**彦阳 YYBMS（BLE Modbus RTU，兼容 Heltec SmartBMS OEM）**、**蓝宝计量板 Lanbao（BLUEBABE FA50 双表，支持中继 BMS 压差及自定义 6 位匹配码）** 与 **陆行电量计 LuXing（EM02 / `EM2APP` BLE Modbus RTU，兼容中继 BMS 单体与温度）**，实时读取真实库仑计 SOC、总电压、充放电电流、单体压差、温度与告警状态；未连车机/控制器时支持 BMS / 计量功率回退与整趟峰值累计（配合功率上限自适应），并提供 **「反转电流 / 功率方向」** 实时开关以兼容分流器/霍尔反接或特殊固件批次。
- **原厂带库仑计车型**：连接车辆蓝牙后直接显示原厂电量与续航。
- **改装锂电 / 无库仑计车型（仪表显示 0%）**：在 **「电量设置」** 中选择电压平台（自动 48V / 60V / 72V）、电池类型（三元锂 / 磷酸铁锂 / 铅酸）与容量（Ah），根据实车电压估算电量。
- **小哈锂电**：在 **「电量设置」** 中开启 **小哈锂电广播读取**，支持绑定单块电池防串台与锁屏刷新。

> 安全说明：手动离线凭证与本机配对密钥分别独立加密存储在本机（iOS Keychain / Android Keystore），不上传网络也不写入诊断日志；蓝牙设置页支持单独左滑删除本机配对密钥。

---

## 本地编译与预览

### 1. 双端构建与单文件主题扩展

- **新增或修改主题**：社区投稿请先阅读 **[社区主题开发与投稿指南](docs/CONTRIBUTING_THEMES.md)**。在 `Sources/NinebotDashCore/Themes/`（社区主题置于 `Themes/Community/`）下新建带 `// @ninebot-theme` 元数据注释的单个 Swift 主题文件，运行 `python3 Tools/sync_themes.py` 即可自动完成双端注册表生成、Android Kotlin 转译与 `NinebotDash.xcodeproj` 工程同步（CI 校验：`python3 Tools/sync_themes.py --check`）。
- **iOS（Xcode 16+）**：用 Xcode 打开 `NinebotDash.xcodeproj`（或运行 `python3 Tools/generate_xcodeproj.py` 重新生成工程）选择签名团队后编译运行。
- **Android（JDK 21）**：进入 `AndroidApp/` 运行 `./gradlew :core:test :app:testDebugUnitTest :app:assembleRelease`。

### 2. macOS 本地预览与离线自测

```bash
# 启动本地 HTTP 预览台（默认 http://127.0.0.1:9888，内置模拟骑行、导航与胎压热插拔开关）
swift run NinebotDashPreview --theme motosport --fps 30

# 运行离线自测与 Swift 核心单元测试
swift run NinebotDashPreview --self-test && swift test

# 导出全部主题 848×480 截图（可加 --keepout-overlay 查看避让区）
swift run NinebotDashPreview --dump-dir ./preview_out --keepout-overlay

# 导出单套主题的 9 格标准评审图集 + 3×3 总览拼图（覆盖多尺寸/跨车型/多遥测态）
swift run NinebotDashPreview --dump-review ./review_out --theme motosport

# Mac 连接仪表 Wi-Fi 后直接推流测试
swift run NinebotDashPreview --target 192.168.1.1 --fps 30 --theme motosport
```

---

## 常见问题

<details>
<summary><strong>1. 车机画面比手机延迟 1–3 秒怎么办？</strong></summary>

通常是因为官方 **「九号出行」** 仍在后台运行并占用了仪表端口：
1. 在多任务后台彻底划掉「九号出行」，回到 NinebotDash 点击 **抢回端口** 或重启投屏（若主界面顶部出现橙色端口占用提示条，说明后台仍存在占用）。
2. 在设置中确认推流帧率为推荐的 `15 FPS`（Wi-Fi 信号一般时过高帧率容易引起车机解码积压）。

</details>

<details>
<summary><strong>2. 一直显示「等待仪表回应」，车机无画面怎么办？</strong></summary>

请依次检查以下 4 项：
1. **Wi-Fi 连接**：确认手机已连接仪表热点（或 Android Wi-Fi Direct 已连上仪表），而非家庭 Wi-Fi 或纯蜂窝网络。
2. **车机投屏状态**：确认仪表已进入投屏等待页面（若已连蓝牙并手动开启了实验性蓝牙开屏开关，可由 App 自动触发）。
3. **系统权限**：iOS 检查「设置 → 隐私与安全性 → 本地网络」；Android / 鸿蒙确认已授予附近设备与定位权限，并关闭后台省电限制。
4. **仪表型号与 IP**：九号 5 寸默认 `192.168.1.1`（Wi-Fi Direct 常见 `192.168.49.1`），4.3 寸默认 `192.168.169.1`，极核 6.2 寸留空或默认 `192.168.0.1` 即可自动扫描子网 `TCP 10930` 发现仪表，可在设置中切换型号或手动指定 IP。

</details>

<details>
<summary><strong>3. 等红灯时动态主题动画会卡住吗？</strong></summary>

不会。仅当车辆静止（`0 km/h`）且无动力输出时，App 会自动降低静止帧率以帮车机清理缓存；一旦起步或产生功率变化即恢复正常帧率。

</details>

<details>
<summary><strong>4. 连接蓝牙是否安全，会修改车辆参数吗？</strong></summary>

日常遥测仅读取车速、功率、电压、电量、续航、原厂胎压胎温、单次里程/运行时长与开关机状态，绝不发送任何改车、锁车、控车指令。一键配对需车主在车旁短按 P 键物理确认，生成的配对密钥仅加密保存在本机；配对成功后开启的「投屏时自动开启仪表画面」（`0x23:0x71` 白名单通知）仅用于唤醒仪表投屏页，可在蓝牙设置中随时关闭。

</details>

<details>
<summary><strong>5. 提示「离线蓝牙凭证与车辆不匹配」/「车辆尚未完成蓝牙配对」或无感解锁扫不到车怎么办？</strong></summary>

- **提示凭证不匹配或未配对**：说明离线凭证与当前车辆不一致、SN（或蓝牙广播名）填写有误，或车辆尚未完成蓝牙配对。使用本机配对的用户可按车上 P 键重新配对。使用手动离线凭证的用户请核对车辆 SN 和凭证。
- **开启无感解锁后扫不到广播**：App 会自动检索系统已连蓝牙设备直接复用，无需关闭无感解锁；若官方「九号出行」仍在后台占链，建议先划掉官方 App 再连接。

</details>

<details>
<summary><strong>6. 连着仪表无网热点投屏时，高德导航能联网吗？</strong></summary>

可以。手机开启移动数据（4G/5G）时，仪表推流绑定仪表热点/直连网卡，高德路线规划、偏航重算与底图加载自动走蜂窝数据；进入隧道或弱网区域时，导航视口会自动切换为本地矢量路线显示。

</details>

<details>
<summary><strong>7. 遇到问题或有建议如何反馈？</strong></summary>

在 App 底部点击 **「导出日志 (.txt)」**（日志已脱敏，不含任何凭证或密钥），前往 [Issues 页面](https://github.com/zyfzsi/NinebotDash/issues) 描述现象并附上日志即可。

</details>

---

## 作者与交流

- **作者**：**@Fancy**（GitHub：[@zyfzsi](https://github.com/zyfzsi)）
- **抖音**：**`@Fancy`** · 抖音号：**`83193588408`**（扫码交流仪表主题与使用反馈）

<div align="center">
  <img src="assets/author-douyin.jpg" alt="作者 @Fancy 抖音名片（抖音号 83193588408）" width="240" />
</div>

---

## 致谢与参考项目

开发过程中参考了以下开源项目的协议分析与实践经验，在此致谢：

- **[xmz28/CarWithin](https://github.com/xmz28/CarWithin)**（AGPL-3.0）：参考其九号多尺寸仪表投屏协议（5 寸 H.264/UDP、4.3 寸 JPEG/UDP、7 寸 H.264/KCP）、UDP `5012/5013` 封包、默认网段、BLE `0x23:0x71` 投屏开屏模式，以及 **极核（ZEEHO）6.2 寸 PXC/MotoPlay 反向 TCP 投屏握手与 `1024×480 / 488 / 484` 尺寸协商规范**。
- **[xmz28/ninebot_pro](https://github.com/xmz28/ninebot_pro)**：参考其 Android 仪表 Wi-Fi Direct (P2P) 连接、心跳节拍与重连防抖实践。
- **[NinebotEnhance](https://github.com/lzl20110/NinebotEnhance)**：参考其 Android 高版本蓝牙（API 26–35）适配与投屏交互思路。
- **[skywind3000/kcp](https://github.com/skywind3000/kcp)**：参考 KCP 线协议规范实现 7 寸仪表零依赖 Swift / Kotlin 兼容客户端。
- **[patman15/aiobmsble](https://github.com/patman15/aiobmsble)**（Apache-2.0）、**[syssi/esphome-jk-bms](https://github.com/syssi/esphome-jk-bms)** 系列（Apache-2.0）、**[yosle/ant-bms-ble](https://github.com/yosle/ant-bms-ble)**、**[gunnicom/NIUyy](https://github.com/gunnicom/NIUyy)**、**[mr-manuel/venus-os_dbus-serialbattery](https://github.com/mr-manuel/venus-os_dbus-serialbattery)**（`heltecmodbus.py`）与 **[lswlc33/maibms](https://github.com/lswlc33/maibms)**（MIT，`LanBaoProtocol` / `LuXingProtocol`）：参考其开源 BLE/Modbus BMS 及计量模块只读协议帧格式、UUID、寄存器映射、校验算法、电流符号约定与测试向量，实现极空 / 嘉佰达 / 蚂蚁 / 达锂 / 天邦达 / 彦阳 / 蓝宝计量板 / 陆行电量计双端只读接入（感谢 [@deanwu333](https://github.com/deanwu333) 在 [#45](https://github.com/zyfzsi/NinebotDash/issues/45) 提供陆行 EM2APP 接入方案与实车验证，以及 [@502134796](https://github.com/502134796) 在 [#48](https://github.com/zyfzsi/NinebotDash/pull/48) 贡献极核 AE3 5 寸 `1600×770` 实车适配与陆行 EM02 实机测试）。
- **[liberty322/NinebotKey](https://github.com/liberty322/NinebotKey)**：仅作蓝牙离线凭证获取的第三方免费开源项目指路参考（与本项目无隶属关系，获取与使用风险自负）。
- **参与实车测试与日志反馈的车友**：感谢在九号 5 寸 / 4.3 寸 / 7 寸、极核 6.2 寸 / AE3 5 寸仪表、iOS / Android / 鸿蒙真机、小哈锂电及陆行 EM02 电量计上的实测反馈。

---

## 开源许可与免责声明

- **开源许可**：本项目源代码采用 **[GNU General Public License v3.0 (GPL-3.0-only)](LICENSE)** 协议开源，并附带依据 GPL-3.0 第 7 条制定的品牌保护与来源区分条款（详见 **[NOTICE](NOTICE)**）。任何复制、修改或衍生分发均须遵循 GPL-3.0 保留完整版权声明、作者署名、修改日期及相同开源许可。
- **品牌保护与非混淆要求（GPL-3.0 §7）**：代码开源不代表授予 `NinebotDash` 项目名、`FluxCluster` 标识、官方 App 图标及 `com.zyfzsi.ninebotdash` 包名的使用权。任何第三方修改版或二次打包分发须更换显著不同的应用名称、图标与 Bundle ID / Application ID，并明确标注为非官方衍生版本（详见 [NOTICE](NOTICE)）。本仓库为 NinebotDash 唯一官方发布渠道。
- **第三方商标与非官方声明**：`Ninebot`、`Segway`、`九号`、`ZEEHO`、`极核` 及相关标识均为各自权利人的注册商标。本项目为独立第三方开源项目，与九号公司（Ninebot / Segway）、极核（ZEEHO / 春风动力）及任何车辆制造商无隶属、合作、授权或背书关系。
- **同人二创与游戏 IP 归属声明**：内置「流萤 · 萨姆」主题属于基于《崩坏：星穹铁道》的非商业粉丝同人致敬二创，相关角色形象、名称及游戏标识之著作权与商标权均归上海米哈游影铁科技有限公司（miHoYo / HoYoverse）所有，与米哈游官方无隶属、合作或授权关系。仓库 `GPL-3.0-only` 协议仅覆盖原创骨骼动画与仪表渲染源码，不包含或转授 `Resources/Firefly/`（及 Android `assets/themes/firefly/`）下相关美术素材的任何权利；严禁将该主题及相关素材用于商业用途（详见 [NOTICE](NOTICE)）。
- **骑行安全免责声明**：本软件按「原样（AS IS）」提供，仅作辅助骑行显示用途。实际车速、电量与行车安全请以车辆原厂显示及道路状况为准，骑行途中请遵守交通法规，切勿低头操作手机。

---

## 支持与请喝咖啡

如果 **NinebotDash** 让你的爱车仪表更炫酷、日常骑行更顺心，欢迎在页面右上角点亮一颗 ⭐ **Star** 支持项目的持续维护与新主题研发，也欢迎分享给更多车友！

如果你想请作者喝杯冰美式提提神 ☕，可以使用支付宝扫码赞赏（完全自愿，感谢每一份鼓励与支持）：

<div align="center">
  <img src="assets/buy-me-a-coffee.jpg" alt="请作者 @Fancy 喝杯咖啡（支付宝赞赏码）" width="260" />
</div>

---

## Star 趋势

感谢每一位点亮 ⭐ **Star** 的车友与开发者！

<div align="center">
  <a href="https://star-history.com/#zyfzsi/NinebotDash&Date">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=zyfzsi/NinebotDash&type=Date&theme=dark" />
      <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=zyfzsi/NinebotDash&type=Date" />
      <img alt="NinebotDash Star History Chart" src="https://api.star-history.com/svg?repos=zyfzsi/NinebotDash&type=Date" width="720" />
    </picture>
  </a>
</div>
