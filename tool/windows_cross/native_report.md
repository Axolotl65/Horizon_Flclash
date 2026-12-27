# Horizon .13 Windows 原生文件静态核验

**可以从 [.13 公开发行包](https://github.com/Axolotl65/FlClash/releases/tag/v0.9.5-horizon.13) 直接取出 Runner 和插件。** 59 个文件在内存中还原，全部与包内 SHA-256 一致。主程序的文件版本为 `0.9.5+2026122010`。原样复用会保留旧构建号。后续版本应按目标版本生成 Runner，重新构建应用快照和 Core、Helper 及其清单。原版文件可用于独立比对。

## 发行与引擎

- [发布清单](https://github.com/Axolotl65/FlClash/releases/download/v0.9.5-horizon.13/manifest.json) 的 Windows AMD64 安装包指向提交 `b1228842fad33c4d7123a8a77cf583f419dd2457`。实际大小 44,102,386 字节，SHA-256 为 `90a5edd0513b007a2dd014308a5443ff8e9f59d542d1d2a2f7b31951fbaf5a56`，与清单相同。
- 该提交的 [工作流](../../.github/workflows/build.yaml) 固定 Flutter 3.50.1。用引擎 `4d35714800b9266b6693a58e1225ecd7e9e45ed7` 对应的 [Windows x64 Release 引擎包](https://storage.googleapis.com/flutter_infra_release/flutter/4d35714800b9266b6693a58e1225ecd7e9e45ed7/windows-x64-release/windows-x64-flutter.zip) 和 [Windows x64 工具包](https://storage.googleapis.com/flutter_infra_release/flutter/4d35714800b9266b6693a58e1225ecd7e9e45ed7/windows-x64/artifacts.zip) 比对，以下两项逐字节相同。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `flutter_windows.dll` | 21,332,480 | `81d227453d4e34da29e399c62d615091ffc712e54fb2ec20010c1c95487e90b6` |
| `data/icudtl.dat` | 864,880 | `325a86063d26334c2eabe1743cea073b612540fbf3d8fc2ef0b5708e3763a8c7` |

`data/app.so` 为 20,087,768 字节的 x86-64 ELF 共享对象。[AOT 探针](probe_aot.py) 读取到原始快照头如下。后续候选生成器可以按此核对同一引擎的完整特征，再验证实际加载。

```text
6b959e9909a17b8e29b0663a6d99e646 product no-asan no-msan no-tsan no-shared_data no-code_comments no-dwarf_stack_traces x64 windows no-compressed-pointers
```

## Runner、插件与运行库

`FlClash.exe` 为 x64，83,968 字节，SHA-256 为 `8cb03cc5f5d135379e04baa3c1b24ef2236d414a1a43d131ae32be00fa5d3b43`。其导入表包含 Flutter 引擎与下表前三个 DLL。三个注册函数逐一对应 [CMake 列表](../../windows/flutter/generated_plugins.cmake)、[注册表](../../windows/flutter/generated_plugin_registrant.cc)、Runner 导入和各插件导出。

| [锁定依赖](../../pubspec.lock) | DLL | 字节 | 静态关联 |
| --- | --- | ---: | --- |
| dynamic_color 2.1.0 | dynamic_color_plugin.dll | 82,944 | DynamicColorPluginCApiRegisterWithRegistrar |
| file_selector_windows 0.9.3+6 | file_selector_windows_plugin.dll | 111,616 | FileSelectorWindowsRegisterWithRegistrar |
| url_launcher_windows 3.1.6 | url_launcher_windows_plugin.dll | 98,304 | UrlLauncherWindowsRegisterWithRegistrar |
| jni 1.1.0 | dartjni.dll | 59,904 | FFI 插件，锁定包的 `src/CMakeLists.txt` 将输出名指定为 `dartjni` |
| rust_api 0.0.1 | rust_api.dll | 1,893,376 | 原生资产清单映射到 Rust Bridge，独立 Rust crate 为 0.1.0 |
| sqlite3 3.7.0 | sqlite3.dll | 1,709,056 | 原生资产清单映射到 Dart FFI |

以上 DLL 均为 x64。版本列取自锁文件，DLL 的静态导入和导出只证明接口对应。对比交接提交 `71b4df7`，`windows/`、`plugins/`、`services/helper/`、`pubspec.lock` 和原工作流无差异。更换插件、原生实现、引擎、架构或原生资产映射后须重新核验。

包内有八个 14.44.35211.0 版 x64 MSVC 运行库，分别为 `concrt140`、`msvcp140`、`msvcp140_1`、`msvcp140_2`、`msvcp140_atomic_wait`、`msvcp140_codecvt_ids`、`vcruntime140`、`vcruntime140_1`。`EnableLoopback.exe` 与仓库文件相同，为导入 `_CorExeMain` 的 i386 托管程序集，文件版本 1.4.3.0。

`FlClashCore.exe` 的 SHA-256 为 `b0096a09ac97eeda8b52acbfcf7fd0fd211624420d36bd59de84df427c1bc8a0`，与包内 `manifest.json` 的 `coreSha256` 及 Helper 二进制内的摘要字符串一致。替换 Core 后沿用[现有构建顺序](../../plugins/setup/setup_hooks/lib/src/build.dart)重新生成 Helper 和清单。

## 复现

使用 Python 3.10+ 和已有的 LLVM `llvm-readobj`，从仓库根目录执行。输入放入被忽略的 `build/` 下的新目录。脚本只读取安装包和 ZIP，在内存还原文件并把 PE 字节经标准输入送给本机静态检查器。脚本固定安装包摘要，专用于此发行包。[Inno 6.7 文件表](https://github.com/jrsoftware/issrc/blob/is-6_7_0/Projects/Src/Shared.Struct.pas)、[压缩格式](https://github.com/jrsoftware/issrc/blob/is-6_7_0/Projects/Src/Compression.Base.pas)及[分块读取与摘要验证](https://github.com/jrsoftware/issrc/blob/is-6_7_0/Projects/Src/Setup.FileExtractor.pas)提供解包依据。

```sh
set -eu
mkdir -p build
work="$(mktemp -d build/windows-native.XXXXXX)"
release="https://github.com/Axolotl65/FlClash/releases/download/v0.9.5-horizon.13"
engine="https://storage.googleapis.com/flutter_infra_release/flutter/4d35714800b9266b6693a58e1225ecd7e9e45ed7"
curl -q -fsSL "$release/manifest.json" -o "$work/manifest.json"
curl -q -fsSL "$release/FlClash-0.9.5-horizon.13-windows-amd64-setup.exe" -o "$work/setup.bin"
curl -q -fsSL "$engine/windows-x64-release/windows-x64-flutter.zip" -o "$work/windows-x64-flutter.zip"
curl -q -fsSL "$engine/windows-x64/artifacts.zip" -o "$work/artifacts.zip"
git diff --exit-code b1228842 71b4df7 -- windows plugins services/helper pubspec.lock .github/workflows/build.yaml
python3 -B -m unittest discover -s tool/windows_cross -p 'native_*test.py' -v
python3 -B tool/windows_cross/native_inventory.py "$work" --llvm-readobj "$(command -v llvm-readobj)"
```

核验范围止于发行文件一致性、二进制格式和接口。未运行安装器或包内代码，未验证 Windows 代码签名、再分发条件、插件实际加载、Helper 启动或新版本打包。正式验收仍须按 [Windows 交接](../../HANDOFF-WIN-CROSS.md) 执行。
