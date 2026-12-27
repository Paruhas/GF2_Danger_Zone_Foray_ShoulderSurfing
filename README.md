# GF2 Danger Zone Foray — Shoulder Surfing Mod (English Fork)

English-localized fork of [Kesunorin/GF2_Danger_Zone_Foray_ShoulderSurfing](https://github.com/Kesunorin/GF2_Danger_Zone_Foray_ShoulderSurfing), adding an over-the-shoulder third-person camera for *Girls' Frontline 2: Exilium* ("Danger Zone Foray" / 危区探遗).

## Fork Additions
- Full **English F10 Settings UI** (`Camera`, `Aiming`, `Controls` tabs) and English Launcher/Attach diagnostics
- **Zero-Code Multi-Client Support & GUI Server Picker:** Automatically detects **Steam Global** (HaoPlay `3308670` & Darkwinter `3347400`), **Bilibili CN**, and **Official Standalone** installations across all drives, with a built-in **Browse...** button for portable folders (no `.env` editing needed)
- **Simultaneous Dual-Client Support:** Run Steam Global and Bilibili CN side-by-side at the same time with safe process selection and serialized binding attachment
- **Pre-flight `GF.DarKov` (4.0+) Detection:** Pre-4.0 Global clients launch cleanly without DLL injection (zero 120s hang) and automatically enable shoulder-surfing once the 4.0 Danger Zone Foray update arrives
- Antivirus/file-lock hardening (`GF2Loader.exe`, `Run-GameAndMod.cmd`, and `GameAOTLoader` cold-start protection)

## Quick Start (GitHub Releases — No Compiler Needed)
1. Download the latest `GF2ShoulderSurfing-v*-EN.zip` from the **Releases** page and extract it.
2. Double-click **`Run-GameAndMod.cmd`** (launches game + attaches mod), **or** open the game yourself and run **`Attach-Mod.cmd`**.
   - If multiple clients (e.g., Steam Global + Bilibili CN) are installed or running, a graphical picker window pops up so you can click which server/process to launch or attach.
   - If your game is in a portable unregistered folder, click **`Browse GF2_Exilium.exe...`** in the dialog once — your folder is saved automatically in `build/saved-clients.json`.
   - If Windows Defender flags `GF2Loader.exe` or `build/GF2ShoulderSurfing*.dll` as a false positive, exclude the extracted folder.

## Controls

| Key | Action |
| --- | --- |
| `F7` | Toggle default camera / over-the-shoulder view |
| `F6` | Swap left / right shoulder |
| `F8` | Capture / release mouse cursor |
| `F9` | Reload `.ini` configuration |
| `F10` | Open / close Settings Panel (`Esc` to close) |

## Build From Source
Requires MSVC x64, C++17, Windows SDK, and Python 3 (for building the standalone `GF2BindingMatcher.exe` semantic matcher). Run inside an **x64 Visual Studio Developer PowerShell**, or set `MSVC_ROOT` and `SDK_ROOT` in `.env` (see `.env.example`):

```powershell
.\Build.ps1
```

To package a portable `.zip` for GitHub Releases:

```powershell
.\Package-Release.ps1
```

## Disclaimer
1. **Account Ban Risk:** This mod uses MinHook runtime function hooking and DLL injection. Using it may violate the game's Terms of Service and can result in warnings, restrictions, or permanent account bans. Do **not** test or use on a primary account.
2. **No Warranty:** Compatibility across game updates or system configurations is not guaranteed.
3. **Liability:** Use at your own risk; neither the upstream author nor fork maintainer is responsible for any loss or damage.

---

# 模组简介（原版说明）

为少女前线2：追放的「危区探遗」提供第三人称越肩视角，兼容原生射击、开镜、方向回避、快捷栏投掷及界面。

## 使用

运行 `Run-GameAndMod.cmd`（或启动游戏后运行 `Attach-Mod.cmd`）

## 操作与功能

| 按键 | 操作                                    |
| ---- | --------------------------------------- |
| F7   | 原视角／越肩视角                        |
| F6   | 左右肩切换                              |
| F8   | 手动捕获／释放鼠标                      |
| F9   | 重读配置                                |
| F10  | 打开／关闭设置；可用 Esc 或关闭按钮关闭 |

- 鼠标控制水平与俯仰镜头，W 沿镜头前方移动，角色举枪跟随瞄准方向；WASD／斜向回避保持对应方向。
- 越肩相机距离、高度、偏移、FOV、平滑和灵敏度可调，支持相机墙面碰撞。
- 肩视角自动保留已识别的原生屋顶淡出组，F7 关闭恢复原生隐藏规则。
- 可扩大原生建筑加载范围，同时保持加载优先级、每次调度预算和卸载滞回。
- 屏幕中心瞄准；有效原生激光存在时使用来源校正，没有插件或未开镜时保持游戏参考点瞄准。
- 红点使用固定开镜视野，倍率红点自动使用 2 倍，精准瞄具自动使用 8 倍。放大动画与当前武器及配件的原生瞄准进度同步。
- 为越肩视角优化的UI显示设计，包括方向正确的声纹、动态血条、体力条等效果

## 源码构建

需要 MSVC x64、C++17 和 Windows SDK。在 x64 Visual Studio 开发者 PowerShell 中运行（或在 `.env` 中配置 `MSVC_ROOT` 与 `SDK_ROOT`）：

```powershell
.\Build.ps1
```

## 免责声明

1. 封号与处罚风险：本项目基于 MinHook 进行函数 Hook 与运行时修改，属于修改客户端内存/执行流程的行为。使用本 Mod 可能违反游戏官方的用户协议或反作弊规则，存在导致账号被警告、限制功能、临时冻结甚至永久封号的风险。请切勿在主力账号上测试或使用。
2. 无担保声明：作者不保证其在所有游戏版本、设备或系统环境下均能正常运行，也不承诺持续更新适配。
3. 责任限制：因下载、编译、注入、运行或使用本 Mod 而产生的任何直接或间接损失（包括但不限于账号封禁、虚拟财产/进度丢失、设备异常或数据损坏），均由使用者自行承担，项目作者概不负责。
