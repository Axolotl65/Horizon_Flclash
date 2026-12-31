# FlClash-Horizon

基于上游 [chen08209/FlClash](https://github.com/chen08209/FlClash)（当前同步至 `v0.9.5`）维护的 Horizon 配套多平台客户端，支持 Windows、macOS、Android 与 Linux，供 Horizon 用户通过浏览器授权后同步设备配置、可视化分流与安全使用。

[构建迁移交接](HANDOFF-WIN-CROSS.md) · [Bettbox 替换评估](BETTBOX-EVALUATION.md)

## 目录结构

### 自有定制代码目录

全部 Horizon 业务能力与测试集中收口在以下目录及独立测试文件中：

- `lib/my_plan/`：Horizon 账户会话与引导（`bootstrap.dart`）、设备信任与自动清理（`device_trust.dart`）、配置完整度校验（`profile_integrity.dart`）、线路偏好与分流导图、列表（`routing_tree_view.dart`、`route_composer.dart`、`route_map.dart`）、出站与外部节点管理（`routing_outbound_sheets.dart`）、低流量 Cloudflare 优选（`cf_optimizer.dart`、`cf_optimizer_sheet.dart`）、本机端口与叠加编译（`ports.dart`、`port_state.dart`、`profile_overlay.dart`）、STUN/DNS 隐私自检（`privacy_probe.dart`）、Horizon 更新桥接（`update_bridge.dart`）及独立本地化文案（`l10n.dart`、`routing_strings.dart`、`profile_strings.dart`）
- `test/my_plan/`：对应的单元测试与组件测试套件
- `core/my_plan_profile_base_test.go`：Go Core 层配置叠加、CF 优选覆盖与私有网段防环路保护的独立单元测试

### 最小侵入上游接点清单

相对 `v0.9.5` 仍保留修改的上游接点如下（按类别划分）：

#### 1. Dart 启动、导航与生命周期接点

| 文件路径 | 作用说明 |
| --- | --- |
| `lib/enum/enum.dart` | 在 `PageLabel` 枚举中新增 `myPlan` 页面标识 |
| `lib/common/l10n_labels.dart` | 将 `PageLabel.myPlan` 的展示标签统一映射为 `Horizon` |
| `lib/views/navigation.dart` | 在导航栏 `dashboard` 下挂载 `MyPlanView` 入口 |
| `lib/bootstrap.dart` | 在应用初始化完成后调用 `myPlanBootstrap(container)` 完成端口水合、未信任清理与钩子挂载 |
| `lib/providers/action.dart` | 引入 `device_trust.dart` 与 `profile_overlay.dart` 供 Provider Action 调度 |
| `lib/providers/actions/system.dart` | 在应用退出链路调用 `wipeUntrustedMyPlanProfilesWithRef(ref)` 清理未信任设备配置 |

#### 首页、配置和模式接点

普通配置继续使用原生卡片和模式偏好。已绑定的配置按 ID 和订阅地址识别，当前账号还要匹配归属才能编辑。首次选中受管配置使用规则模式，进阶模式的临时选择在切换配置后结束。安全模式保留上游恢复入口。

| 接点 | 用途 | 恢复上游行为与回归 |
| --- | --- | --- |
| `lib/providers/state.dart`、`lib/providers/state/navigation.dart`、`lib/views/proxies/proxies.dart`、`lib/providers/actions/proxies.dart` | 过滤受管代理入口，关闭旧选择器，丢弃切换前的延迟选项 | 恢复原有代理组可见条件、选择器和调度逻辑。核对 `state_derived_test.dart` 和 `proxies_action_test.dart` |
| `lib/views/dashboard/dashboard.dart`、`lib/views/dashboard/widgets/{current_outbound,traffic,service_status}.dart` | 受管配置在原生页面壳内使用独立布局，复用启停按钮、紧凑速率与服务状态。经典配置继续用原布局和编辑器 | 移除受管布局分支后可撤掉受管专用参数。运行 `test/views/dashboard/` 与 `test/my_plan/route_preferences_test.dart` |
| `lib/views/profiles/profiles.dart`、`lib/providers/actions/profiles.dart` | 主列表与快速选择按来源分组，原 ID、排序和下载委托保持一致 | 恢复单个原生网格。核对 `profiles_card_test.dart`、`profiles_action_test.dart` 和 `subscription_sync_test.dart` |
| `lib/providers/state/{system,proxies}.dart`、`lib/providers/actions/{setup,common}.dart`、`lib/common/tray.dart`、`lib/manager/tray_manager.dart` | 内核配置、托盘和快捷键共用有效模式。进阶全局需确认，普通模式保留恢复规则的操作 | 同时恢复原生补丁模式、快捷键轮换和托盘菜单。核对 `ports_task_test.dart`、`hotkey_manager_test.dart`、`tray_menu_test.dart` 和 `setup_action_test.dart` |

`lib/my_plan/` 中的 `managed_surface.dart`、`managed_dashboard.dart` 负责归属、模式与首页展示。`route_preferences.dart` 与 `route_composer.dart` 使用服务端返回的账号和模板版本，仅提交修改字段。导图和列表共用草稿。设备会话只对当前绑定的线路树提交带设备版本的修改。旧服务端未声明版本时保留只读。保存结果不明时先回读，已保存后的本机重试只更新订阅。分流页的用量列采用上游主机账期，套餐余量在各标签页共用的顶部显示。

#### 2. 版本检查

| 文件路径 | 作用说明 |
| --- | --- |
| `lib/common/request.dart`、`lib/my_plan/update_bridge.dart` | 用独立的 HTTPS 客户端检查本仓库的正式发布，解析版本并构造固定发布页 |
| `lib/providers/actions/common.dart`、`lib/views/about.dart`、`lib/my_plan/plan_sections.dart` | 共用版本提示、手动检查和自动检查偏好 |

#### 3. 订阅叠加、状态传递与 Core 模型接点

| 文件路径 | 作用说明 |
| --- | --- |
| `lib/models/profile.dart` | 新增 `onProfileResponseHeaders` 回调钩子，在订阅拉取后解析服务端 CF 策略响应头 |
| `lib/models/core.dart` | 新增 `ProfileProxyMeta` 并在 `ProfileBase` 补充 `antiLoopRules` 与 `proxyMeta` 字段 |
| `lib/models/generated/core.freezed.dart` | `core.dart` 模型扩展对应的 Freezed 生成代码 |
| `lib/models/generated/core.g.dart` | `core.dart` 模型扩展对应的 JSON 序列化生成代码 |
| `lib/models/state.dart` | 为 `MakeRealProfileState` 新增可选 `myPlanOverlay` 字段 |
| `lib/models/generated/state.freezed.dart` | `state.dart` 模型扩展对应的 Freezed 生成代码 |
| `lib/common/task.dart` | 在 `_makeRealProfileTask` 中调用 `applyMyPlanOverlayToRawConfig` 应用 Horizon 规则与防环路叠加 |
| `lib/providers/actions/setup.dart` | 在生成运行配置与 `updateConfig` 时注入 `readMyPlanSetupContext` 与 `applyMyPlanModeCoercion` |
| `lib/providers/generated/action.g.dart` | `providers/action.dart` 相关 Riverpod 生成代码同步 |

#### 4. Go Core 核心接点

| 文件路径 | 作用说明 |
| --- | --- |
| `core/protocol.go` | 扩展 `ProfileBase` 与 `ProfileProxyMeta` 结构体，向 Dart 侧透传 `anti-loop-rules` 与 `proxy-meta` |
| `core/profile_base.go` | 提取前置私有网段防环路规则、节点元数据，并支持 `cf-proxy-server-overrides` 覆盖与 `sub-rules` 无损合并 |

#### 5. 构建、发布与仓库维护配置

| 文件路径 | 作用说明 |
| --- | --- |
| `.github/workflows/build.yaml` | 校验发行标签后并行运行 Ubuntu 和 macOS，Windows 依赖 Ubuntu 的输入 |
| `codemagic.yaml` | Codemagic 按标签或手动按分支构建 macOS arm64 候选 |
| `tool/codemagic_macos.py` | 通过 Codemagic API v3 启动标签构建并校验返回的 macOS 制品 |
| `tool/merge_release_manifest.py` | 多平台构建产物合并生成统一 `manifest.json` 与 `SHA256SUMS` 工具 |
| `plugins/rust_api/rust/rust-toolchain.toml` | Rust 工具链版本对齐至 `1.99.1` |
| `.gitignore`、`.gitmodules`、`README.md` | 忽略上游临时 Agent/IDE 配置目录、将公开子模块改为 HTTPS 以便 Codemagic 免 SSH 拉取，并维护本说明文档 |
| 上游模板与元数据清理 | 移除上游自带的 `.github/homebrew_cask_template.rb`、`.github/scripts/*`、`.github/workflows/{issue-gate,pages}.yaml`、`README_zh_CN.md`、`.mcp.json`、`opencode.jsonc` 及 `.agents/` 等编辑/Agent 目录 |

## 主要定制内容

- **设备授权与同步**：由网页唤起或输入服务地址，在浏览器完成授权，确认后应用设备订阅。客户端不收取账号密码或验证码。跨重启恢复依赖系统安全存储，安全存储不可用时仅维持本次会话。
- **仪表盘**：受管布局展示默认线路、剩余额度、入口与纯出口、场景和服务状态。点击场景直接打开对应线路。设备授权方案在网页编辑，客户端支持查看、对比和复测。「本机」提供账号、订阅与同步入口。经典布局保留原有控件和排序。旧登录凭据不再用于恢复会话。已受信配置保留，旧版未受信设备仍执行原定清理。
- **边缘测速**：受管线路可使用订阅提供的 IP 和域名作为候选。自动传输线路默认采用 H3 和 BBR Standard，UDP 不可用或持续严重变慢经复核后，后续连接可暂用 H2。进阶模式在 Cloudflare 优选中可指定仅 H3 或仅 H2，并查看最近的协议和回退原因。手动测速的初筛协议只用于探测。真实代理复核按线路建立连接，比较下载完成情况、耗时和停顿。固定地址保留原线路及传输策略。
- **自动传输**：受管 XHTTP 的 H3 连接默认使用 BBR Standard。标记自动传输的端点优先 H3，建连前确认不可达时尝试同一端点的 H2。标准订阅维持原协议。
- **分节点流量拆解与配额提示**：上下文窗口风格的分节点流量拆解面板，以及三档节点负载与配额门槛着色。
- **低流量两阶段 Cloudflare ASN / CIDR 优选**：内置官方双栈与 Horizon 自定义网段；默认仅执行阶段一轻量探测，可选开启阶段二 Top 3 测速（单节点上限 `<= 1 MB`），并在应用覆盖时保护 XHTTP 拆分下行直连配置。
- **动态可视化分流与网络自检**：支持 15 场景动态自动排版分流导图（分组默认全折叠、状态持久记忆与损坏回退、重心纵向对齐、边端分流防挤叠与多跳路径聚焦高亮）、统一节点出站（`自动 / XHTTP (+5 项传输来源含 HTTP/3) / Mieru`）、外部自定义节点、云端自定义规则、本机端口管理以及 STUN / DNS 隐私自检。

### 应用内更新

经典模式与已连接的设备都可在「关于」手动检查版本。开启自动检查后，应用启动时检查，距离自动检查至少六小时后回到前台再检查。自动检查失败时保留当前版本。

客户端访问 `api.github.com/repos/Axolotl65/Horizon_Flclash/releases/latest`，仅提示更新的正式版本。点击「查看」才会打开对应的 GitHub 发布页。客户端不接收订阅服务指定的安装包或跳转地址，也不自动安装。发布构建需传入与制品一致的 `RELEASE_TAG`。

## 开发与发布

默认分支 `horizon` 从独立源码快照开始，维护定制功能和发布。`main` 保留原有历史供参考。后续按需移植源码，不同步上游 Git 历史。开发前用 `git submodule update --init --recursive` 准备固定依赖。涉及内核布局变更的上游版本需单独评估。

只有推送新建的正式标签 `vX.Y.Z-horizon.N` 才会触发 [build](.github/workflows/build.yaml)。普通提交和手动操作均不会启动构建。先在 `horizon` 提交对应的 `pubspec.yaml`，例如 `version: 0.9.5-horizon.15+2026122012` 对应标签 `v0.9.5-horizon.15`，基础构建号为 `2026122012`。基础号须高于上一次正式发行。经明确授权后，在核对过的提交上创建并推送新标签。CI 检查该提交属于 `horizon` 历史，校验版本并读取基础号。重跑沿用原标签和提交。工作流只上传 Actions 制品，验收后由维护者另行确认发布。

使用 Horizon 配置时，首页集中展示线路、分流和订阅状态，配置页按来源分组。普通模式可指定出口，进阶模式可组合入口、接入方式和出口。导图和列表共用 `route_preferences.dart` 草稿。个人线路编辑要求服务端返回已解析的逐段偏好，保存时通过 PATCH 提交带版本的变更。服务端缺少偏好时，线路页提示加载失败并提供重试。普通订阅继续使用上游流程。受管配置需要新版订阅的保护规则标记，请先更新控制面并刷新订阅。规则、临时全局和直连端口均保留强制分流，应用前请取消本地脚本覆写。隐私检测分开显示本机 DNS 与上游校验结果。

| Actions 制品 | 内容 | 发布前处理 |
|---|---|---|
| `linux-amd64` | AppImage | 核对清单与摘要 |
| `android-arm64-unsigned` | 正式包名、未签名 APK | 用原长期证书本地签名，核对包内容和签名 |
| `macos-arm64` | DMG、构建信息、清单和校验文件 | 解压到 `dist/macos`，与同一提交的其他平台制品合并 |
| `windows-amd64-inputs` | Core、实验性 Windows 内核中间文件、工具链信息 | 供 [Windows 原生工作流](.github/workflows/windows.yaml) 复用 Core 和核对引擎，禁止作为安装包发布 |
| `windows-amd64-candidate` | x64 安装器与清单 | 核对来源、安装结果和摘要 |
| `windows-amd64-verification` | 安装验证报告 | 要求 passed 为真且安装器摘要与候选一致 |

### macOS 自动构建与本机备用

在 GitHub 的 Settings → Environments 创建 `codemagic`，仅允许标签 `v*.*.*-horizon.*`。在该环境的 Variables 设 `CODEMAGIC_APP_ID`，在 Environment secrets 设 `CODEMAGIC_API_TOKEN`。使用有权构建目标应用的 Codemagic 账户令牌。令牌只交给取包步骤，禁止写入仓库、制品或日志。

新建发行标签通过来源和版本检查后，`macos` 与 Ubuntu 并行。Actions 按同一标签和完整提交号启动 `macos-arm64-cached`，按返回的构建编号查询，最长等待 50 分钟。核对应用、工作流、标签、提交后，使用临时地址下载 ZIP。仅接收 `candidate/` 下的 DMG、`build.json`、`manifest.json` 和 `*-SHA256SUMS`。校验构建号、平台、文件名、大小和摘要后上传 `macos-arm64`。工作流不创建发行版。手动试编仍可在 Codemagic 选择 `horizon`，填入完整的 40 位提交号，无需打标签。

缺少凭据、超时或校验失败时，macOS 任务失败，其他平台继续。重跑前按日志中的构建编号检查 Codemagic，启动请求失联或取消 Actions 后远端仍可能运行。重跑 macOS 任务会发起新构建。若已成功，可从该次 Codemagic 构建下载并核对同一提交的四个文件，或采用下方本机备用流程。缺少通过校验的 macOS 制品时停止合并。

Codemagic 跨构建复用 Go 编译缓存和按工作区分开的 Cargo 中间文件。每次重新检出源码、打包和核验，保持 Release 编译参数不变。依赖或工具链变化后，如需重新生成缓存，可在应用的 Caching 页清除该工作流的缓存，再手动构建。

以下仅在需要本机备用打包时执行，使用同一提交和构建号。先在用户主目录之外的临时目录准备干净副本。打包前会检查应用内是否残留本机主目录路径，命中时停止生成镜像。以下命令用于该副本，安装 Flutter 3.50.1、Go 1.27.1、Rust、appdmg 和 Android SDK Build Tools 后执行。先将同一次成功运行的 Linux 和 Android 制品分别解压到 `dist/linux` 与 `dist/android`，保留原清单和校验文件。从该运行的 `build.json` 读取 `tag`、`build_number`，分别设置为 `tag`、`build`，`sha` 设置为该运行的完整提交号。

```bash
set -euo pipefail
test "$(git rev-parse HEAD)" = "$sha"
git submodule update --init --recursive
bundle=core/Clash.Meta/component/ca/ca-certificates.crt
curl -fsSL --retry 3 https://curl.se/ca/cacert-2026-09-25.pem -o "$bundle"
echo "a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505  $bundle" | shasum -a 256 -c -
version="${tag#v}"
sed -i '' "s/^version: .*/version: ${version%%-*}+$build/" pubspec.yaml
flutter pub get --enforce-lockfile
FLUTTER_MACOS_ARM64_ONLY=true dart tool/package.dart macos --arch arm64 --targets dmg --tag "$tag" --env stable --out dist/macos
jq -n --arg tag "$tag" --arg commit "$sha" --arg build_number "$build" \
  '{tag:$tag,commit:$commit,build_number:$build_number}' > dist/macos/build.json
```

### 汇总制品与 Android 签名

将同一运行的 Linux、Android、macOS 制品分别解压到 `dist/linux`、`dist/android`、`dist/macos`。本机备用时保留刚生成的 `dist/macos`。从 Linux 的 `build.json` 读取 `tag`、`build_number`、`commit` 分别作为 `tag`、`build`、`sha`，令 `version=${tag#v}`。

Android 使用从 `v0.9.5-horizon.6` 起的长期签名。用本机 Android SDK 的 `apksigner` 和安全保管的密钥库签名，密码由本机交互输入。保留原 APK，签名结果另存。CI 核对包名 `com.follow.clash`、版本名与 arm64 的 `versionCode`（基础号加 2000）。下例的 `keystore` 是本地密钥库路径。

```bash
apksigner sign --ks "$keystore" --out dist/signed.apk "dist/android/FlClash-$version-android-arm64.apk"
python3 tool/merge_release_manifest.py finalize --tag "$tag" --commit "$sha" --build-number "$build" \
  --android dist/android --signed-apk dist/signed.apk --linux dist/linux --macos dist/macos --dist dist/release
dart tool/package.dart check dist/release
(cd dist/release && shasum -a 256 -c FlClash-*-SHA256SUMS)
```

合并器要求全新输出目录，逐端核对版本、构建号、提交、大小和摘要，再核对 APK 证书与签名前后的内容。只将 `dist/release` 中的三个安装包、`manifest.json` 与 `SHA256SUMS` 校验文件交给人工发布。macOS 临时签名包未公证。

### Windows 原生组装

Ubuntu 成功后自动启动一台 Windows 主机。两阶段绑定同一个运行编号和提交，核对版本、构建号、Flutter 引擎、CA 和前体摘要。Windows 复用 Ubuntu 交叉编译的 x64 Core，原生生成 Runner、插件、AOT、Rust 和绑定该 Core 的 Helper。Flutter、Go 和 Rust 依赖使用缓存。安装器先上传为候选，再执行安装、启动和卸载检查。原安装器重验见[操作说明](tool/windows_cross/README.md)。

正式候选须核对安装报告、提交和各端摘要，通过后将 Windows 安装器合入同一版本的三端目录。仓库工作流只有读取权限。补发前保存原发布资产和清单，用 `dart tool/package.dart merge <原三端目录> <Windows 候选目录> --out <新目录>` 重新核对所有文件，验证原三个安装包的摘要不变并按审批范围更新两个清单。

## 上游致谢与协议

本项目基于 [chen08209/FlClash](https://github.com/chen08209/FlClash) 修改，沿用 [GPL-3.0](LICENSE) 协议。
