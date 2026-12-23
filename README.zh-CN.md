<div align="center">

<img src="docs/assets/hero-bed-vibe-coding.png" alt="SpinMac — 凌晨两点缩在被窝里侧躺玩电脑，笔记本稳稳平放在床上，屏幕画面与触控板同步旋转 90° 对齐视线" width="100%"/>

<br/><br/>

# SpinMac

**天冷不想离开被窝？不用把电脑立着放，让它稳稳平摊在床上，只把屏幕、触控板和多指手势一键跟着转过来。**

纯原生 SwiftUI & AppKit · 联动或独立旋转 · 多指手势全量一致 · **静止 0.0% CPU**

<p>
  <a href="https://github.com/BobbyCats/SpinMac/releases/latest"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD-SpinMac.dmg%20(%E5%85%A8%E6%9E%B6%E6%9E%84)-E25B2A?style=for-the-badge&logo=apple&logoColor=white" alt="下载 SpinMac.dmg"/></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20(Sonoma%20%E2%80%93%2026)-282B30?style=for-the-badge" alt="macOS 14+"/>
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-7B93AC?style=for-the-badge" alt="Apple Silicon 与 Intel 通用"/>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4E6B8A?style=for-the-badge" alt="MIT 开源协议"/></a>
  <a href="https://x.com/BobbyCat2025"><img src="https://img.shields.io/badge/Follow-%40BobbyCat2025-1C1E21?style=for-the-badge&logo=x&logoColor=white" alt="在 X 关注 @BobbyCat2025"/></a>
</p>

<p>
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

</div>

---

## 为什么写了这个小工具

最近大家都在 vibe coding，我也彻底上瘾，经常一写就搞到凌晨。天冷下来以后，晚上实在不想在书桌前干坐着，只想早点钻被窝缩着玩电脑，恨不得睡觉都抱着电脑。

最开始在床上看电脑，我把笔记本平放在床垫上、侧躺用手撑着脑袋看，没撑十分钟胳膊就压麻了，脖子也酸得不行。后来干脆把头放平、试着把笔记本沿着侧面立在床上，屏幕里的文字方向确实跟眼睛对上了，但真立在软绵绵的床垫上根本放不稳，稍微一动就歪斜着要栽倒，一只手得扶着机身防倒，另一只手还得别扭地去够竖起来的键盘和触控板，根本没法顺手操作。

索性自己写了 **SpinMac**。脑袋照样舒舒服服平枕在枕头上，**电脑也照样老老实实平放在床上**（稳当、好打字、好摸触控板），只用软件把屏幕画面和触控板方向一起转过来就行。macOS 在没接外屏时会隐藏屏幕旋转，光转屏幕不转触控板又会让光标和手势全在跟你拧着干。现在只要单手按一下快捷键 `⌥⇧S`，内建屏、触控板连带所有多指手势同步跟着视线走：向左侧躺选 `90°`（顶朝左），向右侧躺选 `270°`（顶朝右），屏和板也可以拆开单独设角度。

<div align="center">
  <img src="docs/assets/before-and-break.png" alt="使用前的两步踩坑演变：平放电脑手撑脑袋撑到手麻脖子酸、改把电脑侧立在软床垫上摇晃难操作，以及记得白天坐直护眼休息的三格漫画" width="100%"/>
</div>

> **顺带说句实在的护眼提醒**
> 天冷窝被窝写代码确实爽，但真别学我天天熬夜侧躺看电脑。双眼焦距不对称特别容易加重散光和视疲劳，颈椎也扛不住。SpinMac 适合临时偷个懒，或者配合桌面特殊摆放姿势使用，该坐起来歇会儿的时候还是得坐起来。

---

## 下载与安装（打开就能用）

1. 前往 [**GitHub Releases**](https://github.com/BobbyCats/SpinMac/releases/latest) 或 [**国内高速直链镜像**](https://jclab.work/downloads/spinmac/SpinMac-latest-universal.dmg) 下载最新的 **`SpinMac-x.x.x-universal.dmg`**（苹果公证全架构通用包，Apple Silicon 与 Intel 芯片 Mac 均可直接运行，需 macOS 14.0+）。
2. 双击打开 `.dmg`，把 **SpinMac.app** 拖进 **Applications（应用程序）** 文件夹。
3. 打开 **SpinMac**，顶部菜单栏会出现图标：
   - **屏幕旋转**装好就能直接用，无需额外权限。
   - **触控板与多指手势旋转**需要授予系统的 **辅助功能（Accessibility）** 和 **输入监控（Input Monitoring）**（系统设置 → 隐私与安全性）。点开 SpinMac 里的「去授权」胶囊即可跳转，勾完自动生效。

<details>
<summary><strong>从源码自己编译（开发者可选）</strong></summary>

需要 **macOS 14.0+** 和 **Swift 6.0+ / Xcode 16+**：

```bash
git clone https://github.com/BobbyCats/SpinMac.git
cd SpinMac

# 跑完单元测试、编译 Release、校验中英双语全量文案并安装到 /Applications/SpinMac.app
./Scripts/build_app.sh

# 或者直接打出 Apple Silicon + Intel 通用拖拽安装包 dist/SpinMac-*.dmg
./Scripts/package_dmg.sh
```

如果需要用自己的 Apple Developer ID 签名（避免本地重编后重复授权）或自签公证 `.dmg`：

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/build_app.sh

SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" \
./Scripts/notarize.sh
```

</details>

---

## SpinMac 能做什么

<div align="center">
  <img src="docs/assets/ui-showcase.png" alt="SpinMac 原生菜单栏控制中心、屏板解耦双语界面与 120fps 方向校准画板" width="100%"/>
</div>

### 1. 左翻身、右翻身，或者屏与板彻底解耦
- **联动模式（默认）**：按 `⌥⇧S` 或点选 `90° / 180° / 270°`，笔记本内建屏与触控板同步旋转。即使外接显示器被设为系统主屏幕，SpinMac 首次启动也会优先默认选中笔记本内建屏，按硬件 UUID 持久记忆你的选屏偏好，并将内建触控板严格绑定到物理内建屏（旋转或查看外接显示器绝不误伤笔记本触控板）。
- **独立模式**：把屏幕和触控板的方向完全拆开。比如屏幕保持 `0°` 横屏不动，桌面上侧放的外接妙控板单独旋成 `270°`，四个角度任意自由组合。
- **关闭模式**：只转屏幕，触控板事件拦截彻底休眠。

### 2. 单手一键快捷键与 10 秒防翻车

<div align="center">
  <img src="docs/assets/shortcuts-keyboard.png" alt="SpinMac MacBook 键盘快捷键位置图：高亮标注 Option+Shift+S 单手一键旋转与 Esc/Return 10秒防翻车确认键" width="100%"/>
</div>

- **`⌥ ⇧ S`**：左手小指轻压 `shift`、大拇指压 `option`、中指或食指轻点 `S`，单手零拧腕一键切换 `0°` 与常用竖屏角（`90°` 或 `270°`），与浏览器和 IDE 零冲突。可在 **偏好设置 → 通用** 随时改键，也能额外绑定“切换触控板模式”的快捷键。
- **`esc` / `return`**：每次切离 `0°` 时，目标屏幕正中央会自动弹出 10 秒确认条；按 `esc` 秒回 `0°`，按 `return` 立刻锁定当前方向，什么都不按 10 秒后自动复原，绝不卡死在竖屏。

### 3. 正着能干的事，转过来照样顺手

| 输入 / 手势 | 旋转后的实际体验 |
| :--- | :--- |
| **指针移动、点击与三指拖移** | 120Hz 零回灌亚像素浮点积分、后台零反冲光标解耦、伴生手势/压力事件坐标同步钉死、多屏边界钳制与左/右/中键精准同步 |
| **双指滚动与惯性** | 连续滚动与惯性向量同步旋转，完整保留你的系统「自然滚动」习惯 |
| **双指左右翻页** | Safari、Chrome、Finder 里的前进后退手势自动对齐眼前左右方向 |
| **三/四指切换桌面与调度中心** | 同时重写 `CGEvent` 与底层 `IOHIDEvent` 的 Dock-swipe 向量，Spaces、Mission Control、App Exposé 照常丝滑 |
| **旋转态防误捏合与智能缩放** | 旋转态默认抑制侧握虎口搭边误触的双指捏合与双击智能放大（可在设置开关，切回 `0°` 自动原样放行） |
| **外接鼠标与物理滚轮** | 基于带内 `IOHIDEvent` `SenderID` 0ms 同步识别硬件源，外接有线或蓝牙鼠标即时归还原生光标并原样透传 |

### 4. 原生菜单栏交互与 120fps 实时校准
- **左键控制中心 + 右键快捷菜单**：左键点托盘图标弹出原生控制面板，多屏连接时提供顶栏一键切屏胶囊与自动切换的笔记本 / 外接显示器硬件姿态图，底栏支持 `中 / EN` 一键双语切换；右键点托盘图标直接展开原生 `NSMenu`，支持切换目标显示器、屏幕方向、触控板模式、界面语言、偏好设置或退出。
- **120fps 实时轨迹校准 & 「向上划一笔自动校准」**：打开 **偏好设置 → 方向校准**，SwiftUI `Canvas` 左右同屏显示物理触控坐标与映射输出。分不清当前躺姿该选 `90°` 还是 `270°` 时，点 **「向上划一笔自动校准」**，顺着眼前的“正上方”划一下就会自动识别并切过去。
- **安静不拖后腿的底层安全细节**：
  - **静止 0.0% CPU**：`0°` 或关闭模式下自动停用双 `CGEventTap`；日常旋转态直接通过带内 `IOHIDEvent` `SenderID` 同步分流，`MultitouchSupport` 触控回调仅在打开「方向校准」画板时按需启动。
  - **独立高优先级事件线程**：事件拦截跑在专属 `.userInteractive` 线程，绝不因为界面动画影响光标跟手度。
  - **10 秒防翻车悬浮条**：切入竖屏或倒置时，目标屏幕正中央弹出确认条，按 `Return` 保留、按 `Esc` 立刻还原，10 秒未确认自动复原。
  - **零负担原生版本检测**：最多每 24 小时静默检查一次更新（不驻留额外守护进程，保持 0.0% 空闲 CPU），自动竞速切换 GitHub 与国内高速镜像，下载完成后强制通过 `CryptoKit` 校验 SHA-256 再打开 `.dmg`。
  - **光标安全底线**：停用、超时、退出或异常终止（`applicationWillTerminate` + `atexit`）都会立即释放 `SkyLight` 抑制租期并恢复原生硬件光标，绝不锁死光标。

---

## 架构总览

<div align="center">
  <img src="docs/assets/architecture.svg" alt="SpinMac 架构管线图" width="100%"/>
</div>

### 关于私有系统框架的透明说明
macOS 公开 API 没有开放内建屏旋转和底层 Dock 手势重写，SpinMac 在运行时动态加载三个系统框架：
- `MonitorPanel.framework`（`MPDisplay.setOrientation:`）：驱动内建与外接显示器原生旋转。
- `MultitouchSupport.framework`（`MTDeviceCreateList` 与触控帧回调）：按需驱动 120fps 实时方向校准画板。
- `SkyLight.framework` / `IOKit`（`SLEventCopyIOHIDEvent`、`SLEventSetIOHIDEvent`、`SLSSetLocalEventsSuppressionInterval`、`IOHIDEvent*`）：带内 `SenderID` 同步识别设备、后台光标解耦、亚像素指针积分及多指切桌面与翻页手势重写。

正因为用到了这些私有框架，**SpinMac 通过 GitHub 开源分发，不上架 Mac App Store**。所有符号都在运行时动态探测加载，并保留安全降级路径。

---

## 常见问题

<details>
<summary><strong>会影响外接鼠标吗？</strong></summary>

不会。SpinMac 通过每条事件自带的 `IOHIDEvent` `SenderID`（`IORegistryEntryID`）同步区分触控板与鼠标；一检测到外接有线或蓝牙鼠标就会瞬时释放光标解耦并原样透传。
</details>

<details>
<summary><strong>外接显示器被设为主屏幕，或旋转外接竖屏时会怎样？</strong></summary>

SpinMac 默认优先选中笔记本内建屏（即使外接屏被设为系统主显示器），并在面板顶栏、右键菜单和偏好设置中提供直观的目标显示器切换。默认的 **「联动 + 仅内建触控板」** 模式下，笔记本内建触控板始终跟随物理内建屏角度：单转外接竖屏时内建触控板保持 `0°`；内建屏已旋转时切去查看或调整外接屏，也不会打断内建触控板的旋转联动。如果桌面上搭配了侧放的外接妙控板，切到 **「独立」** 模式就能单独设角度。
</details>

<details>
<summary><strong>万一 App 意外退出，光标会卡死吗？</strong></summary>

不会。SpinMac 同时注册了 `applicationWillTerminate` 和 C 层 `atexit` 兜底钩子，任何情况下退出都会将 `SkyLight` 抑制窗归零并停用事件拦截。
</details>

---

## 关于作者、参与贡献与协议

作者 **BobbyCat**（X：[`@BobbyCat2025`](https://x.com/BobbyCat2025) · [GitHub](https://github.com/BobbyCats)）。如果这个小工具刚好帮你的 MacBook 稳稳平躺在床上不再栽倒，或者给你带来一点有意思的参考，欢迎来 X 找我玩，我平时常发一些自己随手搓的实用工具和踩坑实录。

<details>
<summary>☕ <strong>如果 SpinMac 帮到你了，欢迎请我喝杯咖啡（Buy Me a Coffee · 微信赞赏）</strong></summary>
<br/>
<div align="center">
  <img src="docs/assets/wechat-coffee.png" alt="请 BobbyCat 喝杯咖啡（微信赞赏码）" width="300"/>
</div>
</details>

<br/>

欢迎提交 Issue、不同 macOS 版本的实测反馈或 PR，详见 [CONTRIBUTING.md](CONTRIBUTING.md)。本项目基于 [MIT License](LICENSE) 开源。
