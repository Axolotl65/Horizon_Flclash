# Windows x64 组装与交叉编译实验

## 发行版验收

[主工作流](../../.github/workflows/build.yaml)在 Ubuntu 任务成功后自动调用 Windows 任务。源码固定为该次提交。Ubuntu 将 Core 的 SHA-256 通过任务输出传给 Windows，Windows 核对后写入构建副本的 `hooks.user_defines.setup.windows_core_sha256`。构建钩子复核摘要并复制 Core，原生生成配套 Helper 和清单，打包后再核对一次。本地未提供该值时沿用 Go 编译。检查 `windows-amd64-verification/verification.json` 的安装器 SHA-256 与 `windows-amd64-candidate` 中的清单一致，要求 `passed` 为真。失败的候选包只供诊断。

[smoke.ps1](smoke.ps1) 只允许在无现有安装、无用户数据的 GitHub 托管 Windows 环境运行。它用临时配置安装并启动应用，检查窗口、原生模块、内核清单和回环 SOCKS5 握手，随后卸载并核对代理、网卡和残留进程。验收不含真实订阅、外网转发、TUN 或管理员服务。签名状态单独记录。

若只有验收脚本需要修复，在 `horizon` 手动运行 [Windows native assembly](../../.github/workflows/windows.yaml)。使用原版本标签，`input_run` 和 `candidate_run` 均填原串行运行编号，`candidate_sha256` 填从原安装器独立核对的 SHA-256。安装步骤失败的已完成运行也可重验。重验跳过编译，核对输入与候选的构建信息、提交和安装包摘要，使用当前工作流的验收脚本。

旧版分开构建的已发布标签仍可填成功的 Ubuntu 编号和单独的 Windows 候选编号及摘要。只填已发布标签和成功的 Ubuntu 编号时，从标签源码重新原生编译，要求标签提交与 Ubuntu 提交相同。发布记录同时保留原生构建和成功重验的链接。更改应用或打包代码后必须重新构建。

## Horizon .13 交叉编译基线

**.13 已有可复核的原生基准，Windows 构建还缺匹配的快照生成器和 MSVC 开发库。** macOS ARM64 上的 Flutter 前端能为 Windows 编译最小程序和 FlClash .13 的 `lib/main.dart`。同引擎自带的 macOS x64、Android x64 快照生成器能写出 ELF 文件，但写入的目标系统都不匹配 Windows。实验未生成可交付的 Windows 客户端。

## 当前工作流产物

单台 Ubuntu 的最后一步复用 [GoBuilder](../../plugins/setup/setup_hooks/bin/windows_core.dart) 构建 Windows amd64 Core，同时通过 `probe_aot.py --app . --kernel-out dist/windows/app.dill --tag "$TAG"` 保留面向 Windows 的 Dart 前端实验结果。下载 `windows-amd64-inputs` 后在解压目录执行 `shasum -a 256 -c SHA256SUMS`。核对 `build.json` 的提交、标签和基础构建号，并用 `flutter.json` 匹配引擎及 Dart SDK。

`app.dill` 只供快照生成器实验，缺少 Flutter 原生资产和完整插件注册。正式组装仍需在同一源码上完成原生 Flutter 构建，并让 Helper 和服务清单使用最终 Core 摘要。原生构建如重新生成 Core，须用该次生成的 Core、Helper 和清单整组验收。此目录不进入正式发布清单。

## 基线与范围

[.13 发布记录](https://github.com/Axolotl65/FlClash/releases/tag/v0.9.5-horizon.13)及其 `manifest.json` 的 Windows 项均指向 `b1228842fad33c4d7123a8a77cf583f419dd2457`。该提交的 `pubspec.yaml` 为 `0.9.5-horizon.13+2026122001`。旧工作流会按运行序号更新构建号，发布清单未写入构建号。Windows 制品为 44,102,386 字节的安装器，[静态解包核验](native_report.md)确认 59 个文件，未执行。

本次使用该提交导出的应用源码、相同的插件与锁文件、已解析的包配置。对比交接提交 `71b4df7`，`windows/`、`plugins/`、`services/helper/`、`pubspec.lock`、工作流及两个子模块指针相同。应用版本、Dart 与 Core 代码有变化。实验使用 Flutter 3.50.1、Dart 3.14.0、引擎 `4d35714800b9266b6693a58e1225ecd7e9e45ed7`。

## 截断到单个构建阶段复现

用 Python 3.10+。从含本工具的仓库根目录执行，`FLUTTER_ROOT` 指向已准备的 SDK，`APP_ROOT` 指向单独准备好的 .13 源码目录，包含子模块和按锁文件解析的 `.dart_tool/package_config.json`。脚本只在临时目录生成中间文件，退出即清理。无 `--gen-snapshot` 时只检查 Dart 前端。

```bash
python3 -B -m unittest discover -s tool/windows_cross -v
python3 tool/windows_cross/probe_aot.py --flutter-root "$FLUTTER_ROOT"
python3 tool/windows_cross/probe_aot.py --flutter-root "$FLUTTER_ROOT" --app "$APP_ROOT"
```

以下负例在 Mac 上应以状态码 1 拒绝。Linux x64 可把 `GEN` 换为本机缓存中的 `linux-x64-release/gen_snapshot` 作负例。在验证候选生成器时，指定可在当前宿主执行、目标为 Windows x64 的受信任生成器。先测最小程序，通过后再测应用。

```bash
GEN="$FLUTTER_ROOT/bin/cache/artifacts/engine/darwin-x64-release/gen_snapshot_x64"
python3 tool/windows_cross/probe_aot.py --flutter-root "$FLUTTER_ROOT" --gen-snapshot "$GEN"
python3 tool/windows_cross/probe_aot.py --flutter-root "$FLUTTER_ROOT" --gen-snapshot "$GEN" --app "$APP_ROOT"
```

| 本机输入 | 前端结果 | 快照检查 |
| --- | --- | --- |
| 最小 `dart:ui` 程序 + Mac x64 生成器 | 保留 Windows 分支 | `x64 macos no-compressed-pointers`，拒绝 |
| 同程序 + `android-x64-release/darwin-x64/gen_snapshot` | 保留 Windows 分支 | `x64 android compressed-pointers`，拒绝 |
| .13 的 `lib/main.dart` + Mac x64 生成器 | 生成 63,022,704 字节的 `app.dill` | `x64 macos no-compressed-pointers`，拒绝 |

`--target-os windows` 作用于前端。快照生成器另按其编译目标写入 [Dart VM 的架构、系统与指针特征](https://github.com/dart-lang/sdk/blob/main/runtime/vm/dart.cc#L990-L1030)。[运行时校验](https://github.com/dart-lang/sdk/blob/main/runtime/vm/app_snapshot.cc#L9065-L9138)会比较版本和完整特征。探针依据 [Dart 快照头布局](https://github.com/dart-lang/sdk/blob/main/runtime/vm/snapshot.h#L20-L55) 检查 ELF 类型、完整 AOT 快照的发布模式及目标平台，仅能排除明显错配。通过后还需比对同版本 Windows 引擎的完整特征并验证实际加载。禁止改写特征字符串。

本次直接调用 `frontend_server`，未注入 Flutter 生成的 Dart 插件注册表、原生资产清单及发行配置。该实验隔离了 Dart 编译阶段，未覆盖 Flutter 组装、Windows 原生程序或插件运行。

## 原生组件与后续验收

- **Runner 与插件**。按 [Flutter 官方 Windows 工具链](https://docs.flutter.dev/platform-integration/windows/setup)及 [CMake](../../windows/flutter/CMakeLists.txt) 的原生路径，现有组装依赖 Visual Studio C++ 工具及 `tool_backend.bat`。评估自有原生包时要核对引擎、架构、Runner 源码、[版本资源](../../windows/runner/Runner.rc)、插件注册与实际 DLL。[插件列表](../../windows/flutter/generated_plugins.cmake) 含 dynamic_color、file_selector_windows、url_launcher_windows 及 FFI 插件 jni。[安装目录](../../windows/CMakeLists.txt) 还要包含 Flutter 引擎、ICU、MSVC 运行库、EnableLoopback、原生资产及应用数据。仓内 EnableLoopback 是 PE32 托管程序集，应与 x64 原生 DLL 分开核对。已从 .13 静态核对引擎、ICU、注册符号和原生资产。Runner 内含旧构建号，仅作为重组对照。
- **Helper**。以 [构建钩子](../../plugins/setup/setup_hooks/lib/src/build.dart) 为准，先固定 Core 最终字节，计算 SHA-256，再把 `CORE_SHA256` 和 `CORE_NAME=FlClashCore.exe` 传给启用 `windows-service` 的 Helper，并写出相同摘要的 `manifest.json`。重新签名或替换 Core 后须重新构建 Helper 和清单，保留 [运行时校验](../../services/helper/src/service/hub.rs)。
- **Rust API**。[原生资产钩子](../../plugins/rust_api/hook/build.dart) 调用 Flutter Rust Bridge。[依赖声明](../../plugins/rust_api/rust/Cargo.toml) 包括 Windows 系统绑定和 QuickJS。锁定的 `rquickjs-sys 0.12.2` 还要编译 C 源。后续需实际验证 MSVC 目标的 C 编译、DLL 链接、Flutter 原生资产映射与加载。

## 从 Mac 交叉编译的结果

在隔离目录导出 `b1228842` 的 core 和对应子模块 `fea29264`，使用 `./cmd/dialoverlay`、`with_gvisor`、`-trimpath` 和配置内的 `v1.19.34`。本机交叉编译输出 71,183,872 字节的 Windows PE32+ x86-64 Core，摘要为 `4d3c4b6494dc7a4b13fe5813ef6d91628416bc7cc311d2bb69f0afcca1d9c648`，与原发行 Core 不同。此实验不声称位级复现。换 Core 必须重建 Helper 和清单，严禁直接替换到旧包中使用。

在已安装 Windows 目标的 Rustup 1.99.1 上按锁文件取齐依赖。使用同一个 Rustup 的 Cargo 与 rustc，避免误用宿主自带工具链。

| 部分 | 已实测 | 仍缺 |
| --- | --- | --- |
| Helper | `cargo check --locked --target x86_64-pc-windows-msvc` 及 windows-service 功能通过。使用新编译的开发 Core 摘要进入 rust-lld 链接 | bcrypt、advapi32、kernel32、ntdll、userenv、ws2_32、dbghelp 等导入库 |
| Rust API | clang-cl 到达 dart-sys 与 rquickjs-sys 编译 | Windows CRT 的 assert.h、stdlib.h 等，尚未链接 |

### 单台 Linux 主机下一轮

1. 依照 [原生核验步骤](native_report.md) 准备固定版本的本地输入。对同一版本的 Windows 目标生成器（可由 Wine 调用）产生的快照，执行 `python3 -B tool/windows_cross/native_inventory.py "$work" --candidate-aot "$out/data/app.so"`。该命令同时比对完整的 Dart VM 版本与特征。插件注册、原生资产和资源打包仍需独立验收。
2. 在有许可的 SDK 环境中验证 [cargo-xwin](https://github.com/rust-cross/cargo-xwin)，确保 C 编译与 Rust 链接均能看到对应 MSVC、UCRT、Windows SDK 目录。先为同一 Core 构建匹配的 Helper，再生成服务清单并核对摘要。不要修改已发布的安装包。
3. 对 .13 匹配的原生目录先单独替换 AOT 验证，再验证整体构建。走新版发行前重新核对 Runner 版本、所有插件与签名。按 [交接文档](../../HANDOFF-WIN-CROSS.md) 补 Windows 启动、服务、托盘、代理、TUN 与错配 Core 拒绝测试。

此次没有开启云端任务、运行安装器、接受 SDK 许可或变更正式发布流程。
