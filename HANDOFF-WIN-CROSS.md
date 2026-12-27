# WIN-CROSS · FlClash 构建迁移交接

[.13 静态基准与跨平台编译记录](tool/windows_cross/README.md)包括 Runner 与原生插件核验、AOT 目标检查和 Rust 阻塞。

## 迁移前任务与约束（历史）

从 .14 起构建入口见 [单主机发布流程](README.md#开发与发布)。Windows 只交付独立中间制品，以下为立项时的基线。

在 [Axolotl65/Horizon_Flclash](https://github.com/Axolotl65/Horizon_Flclash) 的 `horizon` 源码基础上工作。先读 [AGENTS.md](AGENTS.md) 和本文，再看 [当前工作流](.github/workflows/build.yaml)。从下面的环境检查开始，在 Cloud 工作区实施单台 Ubuntu 构建迁移，并独立验证 Windows 交叉编译可行性。交付可审查的改动、可重复执行的命令、测试结果与阻塞证据。不要自行触发远程工作流、推送发布标签、创建 Release、切换线上更新源或接触签名私钥。

**本阶段的交付目标是 Android arm64、Linux amd64 和本地 macOS arm64。Windows 延后。** Windows 实验独立进行，失败不阻塞前三端。当前仓库上传的是迁移前源码，旧工作流仍会创建多个任务。迁移验收前保持手动发版暂停。

| 范围 | 已确定的边界 |
| --- | --- |
| 云端 | 严格一台 Ubuntu x86_64 主机，单次运行只有一个 job。版本准备、依赖、测试、Linux、Android 和产物整理依次执行。仅降低矩阵并发仍会分配多台主机 |
| Mac | 在本地使用同一源码提交、版本和构建号制作 DMG。不调度 GitHub macOS 或第二台云主机 |
| Windows | 首个实验目标是可验证的 AMD64 Core，再验证 Helper、AOT 和便携目录。暂不发安装器，不用旧版文件凑全平台 |
| 发布 | 后续正式制品放在本仓库。旧仓库、旧标签、线上更新源及用户数据保持原状。发布需要单独授权 |
| 安全 | Cloud 使用公开源码、合成输入和隔离构建目录。禁止上传账号凭据、订阅、生产配置、真实签名材料或本机路径。不要接管系统代理、TUN 或 DNS |

[Bettbox 替换评估](BETTBOX-EVALUATION.md) 是独立的选型资料。当前任务沿用 FlClash，不合并第三方客户端。

## 从干净检出开始

应用基线为 `ec29f0d47296502a97dbb99efb6104253e685b1b`，版本 `0.9.5-horizon.14`。迁移从当前分支的最新提交开始，保留交接资料和后续修订。版本参见 [pubspec.yaml](pubspec.yaml) 和 [build_config.yaml](build_config.yaml)。GitHub 下载的源码 ZIP 不包含子模块内容。

在已检出的仓库根目录执行以下命令。Cloud 若在任务执行期禁用网络，应在环境准备阶段完成子模块、SDK、依赖和证书包的下载。缺少依赖时列出具体缺项，不提交本机缓存。

```bash
set -eu
git rev-parse HEAD
git status --short
git submodule update --init --recursive --depth 1 --jobs 2
git submodule status --recursive
test "$(git -C core/Clash.Meta rev-parse HEAD)" = fea29264f541cba170bb8b7dda84697aa1dbcc3b
test "$(git -C plugins/prism_ui rev-parse HEAD)" = cae9a43572bddb9b20b9350ef7fde3f434a758c7
uname -sm
df -h .
(cd core && go version)
```

这两个提交对应当前基线。若日后有意升级子模块，需要单独审查差异，并同步更新锁定值。保持 [原有上游地址](.gitmodules) 和仓库中的 gitlink，不要改为追踪最新分支。

- Flutter 3.50.1，当前 engine revision 为 `4d35714800b9266b6693a58e1225ecd7e9e45ed7`。同时记录实际 Flutter、Dart、engine 和目标架构。应用使用 `flutter pub get --enforce-lockfile`。
- 原 CI 使用 Go 1.27.1，`core/go.mod` 最低声明 1.27.0。Mihomo 由本地 replace 指向子模块。原构建标签为 `with_gvisor`，链接版本取自 `build_config.yaml`。
- Rust 使用项目的两个 Cargo.lock。Android 使用 Java 17、Android SDK 和 NDK r28c。Linux 打包依赖见 [tools.dart](tool/src/package/tools.dart)。记录实际工具版本和磁盘峰值。
- [原工作流](.github/workflows/build.yaml) 在编译前取得固定 CA 包并校验 SHA-256。子模块自带同名占位文件，不能把空文件编进发布包。构建所需的下载、安装及缓存准备应与离线测试分开。

## 迁移一 · 单台 Ubuntu 完成两端

1. 保留 `workflow_dispatch` 和 `horizon` 分支限制。把版本检查和打包放在同一个 Ubuntu job。移除会额外占用主机的 version、平台矩阵和自动发布任务。先校验版本与重复发布，再做耗时构建。默认仅生成待核验制品，macOS 留给本地补齐。
2. 复用 Flutter、Go、Rust、Gradle 和 Pub 缓存。保留现有 Go 检查、CA 校验和锁文件。旧清理脚本在 Linux 构建前会删除 Android SDK，同一主机上须改掉。先产出 AppImage 并保存，再生成 APK。每端必须有独立的输出目录，避免覆盖 manifest。
3. 处理构建号。旧仓库上一版运行序号为 9，旧公式产生基础构建号 2026122010。新仓库的运行序号重新起算，直接套用旧公式会倒退。建议为本次发布显式指定统一构建号，至少 2026122011，核实 APK 分架构偏移后的实际 versionCode。重跑同一发布请求复用相同输入。更新 pubspec 的构建号只发生在构建副本中。
4. [Gradle 签名逻辑](android/app/build.gradle.kts) 在缺失正式签名时可能回退到带 .dev 的应用，或直接失败。明确区分测试包和可在本地签名的正式包，核对 applicationId、版本与证书。不得把调试签名当成发行签名。Cloud 不需要任何长期密钥。
5. 同步调整 [清单合并器](tool/merge_release_manifest.py)、[发布契约](tool/src/package/release_contract.dart)、[契约测试](test/tool/release_contract_test.dart) 和 [发布说明](README.md#开发与发布)。原合并器固定要求四个平台，原测试还读取静态矩阵。当前目标集合必须精确为 android-arm64、linux-amd64、macos-arm64。缺项、重复项、混版、错误提交或摘要不符一律失败。保留原有文件命名、manifest 格式和校验文件。Windows 重新列入前单独验证。
6. 用同一 SHA、标签和构建号核对所有产物。若 CI 或源码提交已经变化，旧 DMG 只作对照，在 Mac 重打。不要修改旧制品的提交字段来通过核验。

以下命令用于检查打包计划。在一次性检出中准备 Flutter 依赖后运行。去掉 `--dry-run` 前检查工具链、构建号、磁盘与签名路径。实际构建需要先完成 CA 准备。

```bash
flutter --version
flutter pub get --enforce-lockfile
tag=v0.9.5-horizon.14
dart tool/package.dart linux --arch amd64 --targets appimage --tag "$tag" --env stable --out dist/linux --dry-run
dart tool/package.dart android --arch arm64 --targets apk --tag "$tag" --env stable --out dist/android --dry-run
```

## 迁移二 · Windows 交叉编译实验

### 先验证最小链路

下面的命令在一次性检出中运行。保留内核构建钩子的拨号统计覆盖、版本和标签。生成覆盖文件的工具在宿主执行，只有最后的 Core 构建指定 Windows 目标。证书写入子模块的构建副本，不提交该文件。

```bash
set -eu
out="$(mktemp -d)"
curl -fsSL --retry 3 https://curl.se/ca/cacert-2026-09-25.pem -o "$out/ca.pem"
echo "a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505  $out/ca.pem" | shasum -a 256 -c -
cp "$out/ca.pem" core/Clash.Meta/component/ca/ca-certificates.crt
(
  cd core
  go run ./cmd/dialoverlay "$out"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath \
    -tags=with_gvisor -overlay="$out/overlay.json" \
    -ldflags='-w -s -X github.com/metacubex/mihomo/constant.Version=v1.19.34' \
    -o "$out/FlClashCore.exe" ./cmd/core
)
file "$out/FlClashCore.exe"
shasum -a 256 "$out/FlClashCore.exe"
```

该命令已在 macOS ARM64、Go 1.27.0 的隔离源码副本生成 Windows x86-64 PE32+。Ubuntu 仍须复现。记录目标、摘要、编译器和源码提交。该检查只证明生成了 Windows Core，无法证明完整客户端可启动。正式实现复用 [GoBuilder](plugins/setup/setup_hooks/lib/src/go_builder.dart) 的输入，避免把样例版本永久写死。

### 按风险拆分验证

| 实验 | 起点和验收 |
| --- | --- |
| Dart 预编译（AOT） | 优先验证相同引擎版本的 Windows x64 快照能否在非 Windows 宿主生成。检查 Flutter 工具的目标 OS、gen_snapshot、原生资产和 data/app.so，先用最小应用再用 FlClash。禁止直接替换为 Linux app.so |
| 原生窗口和插件 | [Runner](windows/runner/CMakeLists.txt)、[插件](windows/flutter/generated_plugins.cmake)、[CMake](windows/flutter/CMakeLists.txt) 依赖 Windows SDK、MSVC、tool_backend.bat。评估可复用的自有 Runner 包，包含对应 Engine、ICU、MSVC 运行库、插件 DLL 和原生资产。引擎、架构、插件或原生代码变化须拒绝不匹配的包。核对 [Runner 版本资源](windows/runner/Runner.rc) |
| Core 与 Helper | [构建顺序](plugins/setup/setup_hooks/lib/src/build.dart) 为 Core 最终字节 → SHA-256 → [Rust Helper](plugins/setup/setup_hooks/lib/src/rust_builder.dart) 和 manifest。目标 x86_64-pc-windows-msvc，启用 windows-service。可评估 cargo-xwin。修改或签名 Core 后都要重新生成依赖它的产物。保留 [运行时完整性检查](services/helper/src/service/hub.rs) |
| Rust API | 单独检查 [Rust API](plugins/rust_api/rust/Cargo.toml) 的 Windows 系统绑定、QuickJS 原生依赖和 [构建钩子](plugins/rust_api/hook/build.dart)，核对 DLL 的依赖和架构 |
| 组装和验收 | 先复现 [Windows 便携目录](windows/CMakeLists.txt)，再考虑 [Inno Setup](tool/src/package/windows.dart)。实际 Windows 验收需覆盖干净启动、版本、插件、Helper 启停、Core 校验、系统代理、TUN、DNS、升级和卸载。无 Windows 环境时明确记为未验证 |

原生 Windows 构建路径保留。不要仅移除 [打包器宿主判断](tool/package.dart) 就宣称支持交叉编译。Cloud 没有 Windows SDK、匹配的原生包或实机时，输出首个失败步骤、缺项和最小复现实验。不要额外启动 Windows 或 macOS 云主机。

### 可参考的上游

- [Bettbox 的 Windows 工作流](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/.github/workflows/build.yaml#L374-L490) 在 Windows 上分阶段构建和签名。参考 Core 和 Helper 顺序。
- [Flutter Windows 工具链](https://docs.flutter.dev/platform-integration/windows/setup) 说明原生宿主要求。[cargo-xwin](https://github.com/rust-cross/cargo-xwin) 可用于验证 Rust 部分。
- [flutter-cross-toolchain](https://github.com/AimesSoft/flutter-cross-toolchain) 使用 macOS 宿主和预编译 Runner。默认包不含 FlClash 插件。Linux 宿主能力、当前引擎匹配和完整客户端运行均需独立验证。

## 验收与交回

- 运行相关的 Go、Flutter 和打包测试。可从 `flutter test test/tool/flutter_pin_test.dart test/tool/package_test.dart test/tool/release_contract_test.dart` 开始，记录旧测试假设与迁移后结果。补齐真实三端清单、缺 macOS、错误提交和摘要不符的用例。
- 给出一份可复现的 Linux 构建记录，列出单 job 执行顺序、版本号、产物、耗时和磁盘峰值。区分计划检查、真实编译、签名验证和终端运行。
- 交回 Windows 各组件的实测状态、失败证据和所需的最小原生环境。报告剩余本地步骤，保留原有原生构建途径。将源码改动与测试记录交给维护者审阅，正式发布另行操作。
