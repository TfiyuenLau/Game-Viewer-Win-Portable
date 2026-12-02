<div align="center">

# 网易 UU 远程（GameViewer）免管理员便携版

**无需管理员权限 · 不弹 UAC · 官方签名 100% 零篡改 · 解压即用的 Windows 绿色便携版**

[![Latest Release](https://img.shields.io/github/v/release/TfiyuenLau/Game-Viewer-Win-Portable?style=flat-square&logo=github&label=Latest%20Release)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest)
[![Auto Release](https://img.shields.io/github/actions/workflow/status/TfiyuenLau/Game-Viewer-Win-Portable/release-portable.yml?style=flat-square&logo=githubactions&label=Auto%20Release)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/actions/workflows/release-portable.yml)
[![License: MIT](https://img.shields.io/github/license/TfiyuenLau/Game-Viewer-Win-Portable?style=flat-square&color=blue)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0078D6?style=flat-square)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest)

**简体中文** | [English](README_en.md)

[30 秒快速上手](#30-秒快速上手普通用户) · [功能与权限边界](#功能支持与无管理员权限边界) · [高级配置](#高级配置portableini-与命令行参数) · [工作原理与安全性](#工作原理与安全性说明) · [自动追踪与门禁](#自动版本追踪与兼容性门禁) · [本地构建](#本地自行构建与验证) · [常见问题](#常见问题-faq)

</div>

---

## 为什么做这个项目 / 核心亮点

在公司办公电脑、学校机房、实验室终端或随身 U 盘环境中，用户往往没有 Windows 管理员权限——官方安装包不仅强制要求 UAC 提权，还会注册系统服务、安装内核驱动并向 `C:\ProgramData` 写入配置。

本项目通过极简的用户态启动封装与轻量级导入表垫片，让网易 UU 远程（`GameViewer`）在**标准普通用户权限**下干净、安全地运行：

- **零管理员权限 / 零 UAC 弹窗**：全程以普通用户权限（`asInvoker`）运行，不注册 Windows 服务，不安装内核驱动，受限账户也能即开即用。
- **官方二进制 100% 原封不动**：`bin\GameViewer.exe` 与 `bin\GameViewerServer.exe` 不做任何反编译修改或补丁注入，完整保留网易官方 `NetEase (Hangzhou) Network Co., Ltd` Authenticode 数字签名。
- **真正的 `.\Data\` 便携隔离**：通过约 10 KB 的 `bin\version.dll` 转发垫片，将 `ProgramData` 与 `LocalAppData` 重定向至当前目录下的 `.\Data\`，不污染宿主机系统盘，完美支持 U 盘随身携带以及含中文、空格的解压路径。
- **与已安装版本安全共存**：默认 `isolate_ipc=auto` 会自动探测宿主机是否运行官方版 `GameViewerService` / `GameViewerServer`；若检测到冲突，自动切换到独立 IPC 命名空间（`_PORTABLE` 后缀），互不干扰、不触碰宿主机服务。
- **退出零残留后台进程**：通过 Win32 Job Object（`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`）托管客户端与服务端，关闭主窗口即自动通知并清理全部子进程，不留后台驻留。
- **每日自动追踪 + 7 项兼容性门禁**：GitHub Actions 每日巡检网易官方更新通道，先过 7 项二进制/IPC/导入表校验，再在 `windows-latest` 上跑完端到端冒烟测试才发布新版本；如上游发生破坏性变更则自动阻断发布并提交诊断 Issue。

---

## 30 秒快速上手（普通用户）

1. **下载最新版**：前往 [**GitHub Releases 最新版本**](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest)，下载 `GameViewer-Portable-<版本号>.zip`（可同时下载 `SHA256SUMS.txt` 校验文件完整性）。
2. **解压到任意目录**：将压缩包解压到桌面、个人文件夹或 U 盘等任意有写入权限的位置（支持中文和空格路径）。
3. **双击启动**：打开解压后的文件夹，双击 **`GameViewerPortable.exe`** 即可正常登录和使用。

所有运行数据均集中保存在便携目录内部，便于备份与迁移：

```text
GameViewer-Portable-<版本号>\
├── GameViewerPortable.exe        # 入口启动器（双击运行）
├── GameViewerService.exe         # 用户态进程托管器（非系统服务）
├── portable.ini                  # 便携模式配置文件
├── bin\                          # 网易官方原始程序 + ~10 KB version.dll 垫片
├── Data\
│   ├── ProgramData\Netease\GameViewer\   # 账号配置、设备设置、远程协助码
│   └── LocalAppData\GameViewer\          # 客户端偏好与 WebView2 缓存
├── config\                       # 编解码能力缓存与局部配置
└── log\                          # portable-supervisor.log / client / server 日志
```

---

## 功能支持与无管理员权限边界

在开始使用前，请先了解标准用户权限下的功能支持范围，以便合理预期：

| 使用场景 / 功能模块 | 便携版支持状态（标准用户） | 说明 |
|---|---|---|
| **主控端（Controller）**<br>短信/扫码/自动登录、设备列表、远程桌面查看与操控、剪贴板同步、文件传输、WebView2 界面、远程终端 | ✅ **完整支持** | 仅依赖 Microsoft Edge WebView2 Runtime（Windows 10/11 通常已预装）。 |
| **被控端（Host，用户态降级模式）**<br>普通交互式桌面画面采集、鼠标/键盘输入、音频回环、远程协助码 | ✅ **支持（普通用户桌面范围）** | 无内核输入驱动（`uuycinput.sys`）时，`GameViewerServer.exe` 会原生优雅回退至 `SendInput`。 |
| **UAC 安全桌面 / 锁屏界面 / 管理员权限窗口 / `Ctrl+Alt+Del` (`SendSAS`)** | ❌ **不支持（预期限制）** | 受 Windows UIPI 与 Session 0 安全边界限制，Medium-IL 标准用户进程无法捕获安全桌面或向 High-IL 提权窗口注入输入。 |
| **内核与虚拟设备驱动**<br>`GameViewerIddDriver`（虚拟屏）、`ViGEmBus`（虚拟手柄）、`uuycinput`、`nevaudio`（虚拟音频） | ❌ **不支持（预期限制）** | 需要管理员权限安装系统驱动；便携版已纯净剔除驱动文件，服务端会自动降级运行。 |
| **内置自动更新（`Upgrade.exe`）** | ⛔ **已禁用 / 移除** | 避免更新器弹出 UAC 或覆盖破坏便携目录；如需升级请直接下载新版 Release 或本地重新构建。 |
| **注册表写入** | ℹ️ **仅写入当前用户 `HKCU`** | 客户端 UI 状态写入 `HKCU\Software\Netease\GameViewer`；`HKLM` 写入失败会被服务端安全忽略，不影响功能。 |

---

## 高级配置（`portable.ini` 与命令行参数）

### 1. 配置文件：`portable.ini`

位于便携版根目录，默认内容如下：

```ini
[Portable]
redirect_paths=1
isolate_ipc=auto
keep_server_on_exit=0
```

| 配置项 | 可选值 | 默认值 | 说明 |
|---|---|---|---|
| `redirect_paths` | `1` / `0` | `1` | `1` 将 `FOLDERID_ProgramData` 与 `FOLDERID_LocalAppData` 重定向至 `.\Data\`；`0` 使用系统默认路径。 |
| `isolate_ipc` | `auto` / `1` / `0` | `auto` | `auto` 在检测到宿主机已有 `GameViewerService`/`GameViewerServer` 时自动为 5 个 IPC/互斥量/事件名追加 `_PORTABLE` 后缀；`1` 始终隔离；`0` 始终使用默认名称。 |
| `keep_server_on_exit` | `0` / `1` | `0` | `0` 在主界面退出时优雅通知并经 Job Object 结束 `bin\GameViewerServer.exe`；`1` 退出界面后保留后台服务继续运行。 |

### 2. 命令行参数

```powershell
GameViewerPortable.exe [--isolated] [--no-shim] [--auto-run] [uuremote://...]
```

| 参数 | 说明 |
|---|---|
| `--isolated` | 强制启用独立 IPC 命名空间（`_PORTABLE` 后缀），覆盖 `portable.ini` 中的 `isolate_ipc`，便于与官方已安装版同时运行。 |
| `--no-shim` | 禁用 `ProgramData` / `LocalAppData` 路径重定向，直接使用宿主机系统目录。 |
| 其它参数（如 `--auto-run`、`-w`、`uuremote://...`） | 原样转发给 `bin\GameViewer.exe`。对同一便携目录重复运行 `GameViewerPortable.exe` 时，会自动激活已有实例而不会重复拉起第二个服务端。 |

**常见用法示例：**

```powershell
# 强制以完全隔离模式启动（与宿主机官方版并行）
.\GameViewerPortable.exe --isolated

# 以自启动参数静默拉起并传入协议链接
.\GameViewerPortable.exe --auto-run "uuremote://..."
```

---

## 工作原理与安全性说明

### 架构流程

```mermaid
flowchart TD
    User["GameViewerPortable.exe (入口启动器 · 单实例检测 · CLI 参数转发)"] --> Sup["GameViewerService.exe (用户态托管器 · asInvoker · 非系统服务)"]
    Sup --> Job["Win32 Job Object (退出自动清理) + ServiceMonitor 保活事件"]
    Job --> Svr["bin/GameViewerServer.exe (官方原版 · 网易数字签名完整)"]
    Job --> Cli["bin/GameViewer.exe (官方原版 · 启动令牌 · 网易数字签名完整)"]
    Svr -. 静态加载 .-> Shim["bin/version.dll (~10 KB · 转发至 System32 + 进程内 IAT 垫片)"]
    Cli -. 静态加载 .-> Shim
    Shim --> Data["路径重定向: SHGetKnownFolderPath -> Data 目录"]
    Shim --> Scm["宿主机服务保护: 安全屏蔽 OpenServiceW(GameViewerService)"]
    Shim --> Ipc["并发 IPC 隔离: 按需追加 _PORTABLE 后缀"]
```

### 为什么安全、透明且不破坏签名？

1. **零二进制篡改**：`bin\GameViewer.exe` 与 `bin\GameViewerServer.exe` 原样提取自网易官方安装包，**一个字节也不修改**，因此两者的 `NetEase (Hangzhou) Network Co., Ltd` Authenticode 数字签名 100% 有效，`GameViewerServer.exe` 内部对 Named Pipe 通信方的 `WinVerifyTrust` 签名校验也能原生通过。
2. **仅做标准用户态封装**：本项目不涉及任何 UAC 绕过、权限提升或内核修改。根目录的 `GameViewerService.exe` 是完全开源的用户态进程托管器，仅用于满足官方客户端的启动门禁与 `ServiceMonitor` 生命周期管理。
3. **纯净的 `version.dll` 转发器**：`bin\version.dll` 仅依赖 `KERNEL32.dll` 编译（`-nostdlib`），将全部 17 个标准导出函数转发给系统 `C:\Windows\System32\version.dll`；当环境变量 `GV_PORTABLE_ROOT` 未设置时表现为 100% 纯透传。
4. **剔除跨系统兼容隐患**：构建脚本会自动排除官方安装程序附带的 5 个宿主机 `System32` 系统 DLL（`dbghelp.dll`、`devobj.dll`、`profapi.dll`、`umpdc.dll`、`userenv.dll`），避免跨 Windows 10/11 版本运行崩溃。

> 想深入了解 NSIS 解包陷阱、三大启动硬门禁、5 个 IPC 标识符以及 IAT Hook 细节，请阅读技术架构文档：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 自动版本追踪与兼容性门禁

本项目通过 GitHub Actions 工作流 [`.github/workflows/release-portable.yml`](.github/workflows/release-portable.yml) 实现无人值守的版本同步与质量守门：

1. **每日巡检 + 手动触发**：每天定时（`17 2 * * *` UTC，即北京时间每日 `10:17`）自动检查更新；同时支持手动 `workflow_dispatch`（可选自定义 `installer_url`、`force_rebuild` 或 `dry_run` 演练）。
2. **官方接口解析与签名校验**：[`scripts/resolve-latest-uuyc.ps1`](scripts/resolve-latest-uuyc.ps1) 请求网易官方下载接口（`https://api.nrd.nie.163.com/api/v1/release/dl/1?channel=gwqd`）获取最新官方安装包 CDN 链接与版本号，下载后强制校验网易 Authenticode 签名。
3. **7 项兼容性硬门禁**：[`scripts/check-compatibility.ps1`](scripts/check-compatibility.ps1) 在编译打包前检查 7 项核心不变量：
   - 官方 `GameViewer.exe` / `GameViewerServer.exe` 的网易有效数字签名；
   - 启动令牌 GUID 仍存在于客户端与启动器中；
   - `GameViewerService.exe` 进程检测逻辑未变更；
   - 5 个核心 IPC 管道 / 互斥量 / `ServiceMonitor` 事件标识符未变更；
   - 静态 PE 导入表完整保留 `VERSION.dll`、`SHELL32.dll!SHGetKnownFolderPath`、`ADVAPI32.dll!OpenServiceW`；
   - 上游未自带冲突的 `version.dll`；
   - 主程序清单仍为非提权模式（不含 `requireAdministrator`）。
   - **安全熔断**：若网易某次更新破坏了任意一项不变量，工作流会**立即中止发布**并自动创建一个带完整诊断报告的 `upstream-breaking-change` Issue，绝不向用户推送坏包。
4. **云端编译与 E2E 冒烟测试**：通过门禁后，使用 `llvm-mingw` 编译 3 个 C 组件并生成 `GameViewer-Portable-<版本号>.zip` 与 `SHA256SUMS.txt`，接着在 `windows-latest` 上执行 [`scripts/smoke-test-portable.ps1`](scripts/smoke-test-portable.ps1)（含中文+空格路径解压、实时拉起验证、IPC 就绪检查、`Data\` 重定向核验及退出零残留检查），全部通过后自动发布 GitHub Release `v<版本号>`。

---

## 本地自行构建与验证

如果你希望在本地自己从官方安装包重新构建便携版，只需准备以下环境：

- **PowerShell 5.1+** 或 **PowerShell 7+**
- **7-Zip**（`7z.exe` 位于 `PATH` 或 `C:\Program Files\7-Zip\7z.exe`）
- **llvm-mingw**（`gcc.exe` 与 `windres.exe` 位于 `PATH` 或 Scoop `llvm-mingw` 目录）

```powershell
# 1.（可选）直接从网易官方接口下载最新版安装程序并自动验签
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\resolve-latest-uuyc.ps1 -DownloadTo .\uuyc_latest.exe

# 2.（可选）单独运行 7 项兼容性门禁检查（build-portable.ps1 默认也会自动执行）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-compatibility.ps1 -InstallerPath .\uuyc_latest.exe

# 3. 构建便携版 ZIP 与 SHA256SUMS.txt（若仓库根目录已有 uuyc_*.exe 可省略 -InstallerPath）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-portable.ps1 -InstallerPath .\uuyc_latest.exe -WriteChecksum

# 4. 运行本地端到端冒烟测试（ZIP 洁净度、中文空格路径解压、实时 IPC 及零残留退出验证）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\smoke-test-portable.ps1 -ZipPath .\dist\GameViewer-Portable-*.zip
```

构建完成后，产物将输出在 `.\dist\GameViewer-Portable-<版本号>.zip` 及 `.\dist\SHA256SUMS.txt`。

<details>
<summary>📂 查看仓库目录结构</summary>

| 路径 | 用途 |
|---|---|
| [`src/portable/common.h`](src/portable/common.h) | 路径解析、`portable.ini` 读取、CLI 参数处理与目录级单实例互斥量公共头文件 |
| [`src/portable/GameViewerPortable.c`](src/portable/GameViewerPortable.c) | 轻量级用户入口启动器（`GameViewerPortable.exe`） |
| [`src/portable/GameViewerService.c`](src/portable/GameViewerService.c) | 用户态进程托管器、`ServiceMonitor` 事件宿主与 Job Object 清理逻辑 |
| [`src/portable/version_shim.c`](src/portable/version_shim.c) / [`version_shim.def`](src/portable/version_shim.def) | `bin\version.dll` 导出转发器与进程内 IAT 垫片源码及导出定义 |
| [`src/portable/app.rc`](src/portable/app.rc) / [`app.manifest`](src/portable/app.manifest) | `asInvoker` 清单与资源定义 |
| [`scripts/resolve-latest-uuyc.ps1`](scripts/resolve-latest-uuyc.ps1) | 网易官方最新版本解析、下载与 Authenticode 签名校验脚本 |
| [`scripts/check-compatibility.ps1`](scripts/check-compatibility.ps1) | 7 项二进制 / IPC / IAT 兼容性硬门禁检查脚本 |
| [`scripts/build-portable.ps1`](scripts/build-portable.ps1) | 可复现解包、编译、验签、洁净度检查与 ZIP 打包脚本 |
| [`scripts/smoke-test-portable.ps1`](scripts/smoke-test-portable.ps1) | 自动化端到端便携验证与宿主机零污染测试脚本 |
| [`.github/workflows/release-portable.yml`](.github/workflows/release-portable.yml) | 每日自动检查更新、门禁校验、云端构建、冒烟测试与 Release 发布工作流 |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | 详细技术架构与逆向分析参考文档 |

</details>

---

## 常见问题 (FAQ)

<details>
<summary><strong>Q1：公司或家里的电脑已经安装了官方版 UU 远程，运行便携版会互相冲突吗？</strong></summary>

不会。默认配置 `isolate_ipc=auto` 会在启动时自动检测宿主机上是否已有 `GameViewerService` 或 `GameViewerServer` 运行：
- 如果检测到，自动启用 `_PORTABLE` 独立 IPC 命名空间；
- `bin\version.dll` 会拦截对宿主机 `GameViewerService` 的 `OpenServiceW` 调用，绝不会重启或干扰宿主服务；
- 所有配置与缓存均写入便携目录内的 `.\Data\`，不会修改宿主机 `C:\ProgramData`；
- 如需手动强制隔离，可在命令行追加 `--isolated`，或在 `portable.ini` 中设置 `isolate_ipc=1`。

</details>

<details>
<summary><strong>Q2：打开后界面空白或提示缺少 WebView2 Runtime 怎么办？</strong></summary>

网易 UU 远程的客户端界面依赖 **Microsoft Edge WebView2 Runtime**。Windows 11 以及绝大多数已更新的 Windows 10 系统均已内置该组件；如在精简版系统或旧版 Windows 10 上缺失，请前往微软官网下载并安装 **Evergreen WebView2 Runtime** 后再重新启动。

</details>

<details>
<summary><strong>Q3：Windows Defender 或第三方杀毒软件误报 <code>GameViewerPortable.exe</code> / <code>bin\version.dll</code> 怎么办？</strong></summary>

开源项目自编译的未签名小型 C 启动器以及同目录的 `version.dll` 转发模块，容易触发部分安全软件的通用启发式规则误报。你可以按以下方式独立核验安全性：
1. 核对 GitHub Releases 随包发布的 `SHA256SUMS.txt`，所有发行包均由 GitHub Actions 公开构建日志透明产出；
2. 右键查看 `bin\GameViewer.exe` 与 `bin\GameViewerServer.exe` 的「属性 → 数字签名」，确认其仍为有效的网易官方签名；
3. 直接审计 [`src/portable/`](src/portable/) 下的精简 C 源码，并按上方「本地自行构建」步骤在自己机器上编译。

确认安全后，将便携版解压目录加入杀毒软件排除项即可。

</details>

<details>
<summary><strong>Q4：作为被控端使用时，为什么无法点击 UAC 弹窗、锁屏界面或管理员权限运行的软件？</strong></summary>

这是 Windows 操作系统 **UIPI（用户界面特权隔离）** 与 **Session 0 安全桌面** 的原生安全机制决定的：未提权的标准用户进程无法读取安全桌面画面，也无法向管理员权限（High-IL）窗口注入鼠标/键盘事件。本项目坚持不做任何提权或安全绕过；如果某台设备需要作为常驻被控端处理 UAC、锁屏或虚拟屏/手柄透传，请在该设备上使用网易官方完整安装包。

</details>

<details>
<summary><strong>Q5：如何升级便携版并保留已登录的账号和配置？</strong></summary>

1. 完整退出当前运行的便携版 UU 远程；
2. 从 [Releases](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest) 下载并解压新版本 ZIP 到新目录；
3. 将旧目录中的 `.\Data\`、`.\config\` 以及你自定义修改过的 `portable.ini` 复制到新目录中，然后运行新版的 `GameViewerPortable.exe` 即可。

</details>

<details>
<summary><strong>Q6：如何彻底卸载并清理干净？</strong></summary>

正常退出程序后（后台进程会自动随 Job Object 全部终止），直接**删除整个便携版文件夹**即可完成卸载。如果你还希望清理客户端保存在当前用户下的界面偏好设置，可手动删除注册表项 `HKCU\Software\Netease\GameViewer`。

</details>

---

## 免责声明与开源协议

> **免责声明**：本仓库**仅包含**开源构建脚本、用户态便携启动封装源码、垫片代码及 CI 自动化配置，**不存储也不分发**任何修改过的网易专有文件。所有官方程序文件均在构建阶段直接从网易官方下载接口获取，并完整保留 `NetEase (Hangzhou) Network Co., Ltd` 原始 Authenticode 数字签名。本项目为独立开源社区工具，与网易（NetEase）无任何官方从属或赞助关系，请遵守相关软件使用条款与所在单位的合规要求。

本项目开源代码基于 [MIT License](LICENSE) 协议发布。
