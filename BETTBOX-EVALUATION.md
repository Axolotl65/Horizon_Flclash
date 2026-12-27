# Bettbox 能否替代 FlClash

**建议保留 FlClash 作为当前发行客户端，先验证低内存构建和后台调度，再决定是否迁移。** Bettbox 有独立的转发优化和后台资源管理，值得做同机对照。直接切换会同时改变界面、内核、接入层和更新链路，很难分清性能收益来自哪里。本文只作选型评估，无替换、合并或发版授权。

## 对照范围

| 对象 | 版本 | 证据边界 |
| --- | --- | --- |
| FlClash Horizon | 本仓库 `ec29f0d4`，0.9.5-horizon.14，Flutter 3.50.1，Mihomo 子模块 `fea29264` | 源码核查、隔离编译和少量 Go 测试 |
| Bettbox 发行版 | [v1.20.6](https://github.com/appshubcc/Bettbox/releases/tag/v1.20.6)，`95850991` | 发行说明和 [构建参数](https://github.com/appshubcc/Bettbox/blob/95850991cba269a3ddbe36f1d49cf010a37d9598/setup.dart#L137-L155) |
| Bettbox 开发版 | [fcc1df4e](https://github.com/appshubcc/Bettbox/tree/fcc1df4ec1de218a6ab9f0bda739e683fa289b50)，pubspec 1.20.7，Flutter 3.47.9 | 本文源码链接均锁定该版本，另有标注除外。[比发行版多 14 个提交](https://github.com/appshubcc/Bettbox/compare/v1.20.6...fcc1df4ec1de218a6ab9f0bda739e683fa289b50)，包括 macOS 更新验证相关改动 |

目前没有两款客户端同机、同负载的对照数字。用户体感和 [Bettbox 的性能说明](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/README.md#L48-L53) 是实验起点。未运行 Bettbox 二进制，也未把第三方代码导入本仓库。

## 最可能产生差异的四处实现

### 1. 先确认比较的是哪一版内核

Bettbox 的 [构建标签](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/setup.dart#L137-L159) 会改变功能集合。默认分支开启 `with_low_memory`，同时排除 EasyTier、Tailscale、ZeroTier、Fake TCP 和 Naive。传入 `--standard` 会启用 `with_gvisor`，其中 Android armeabi-v7a 仍启用低内存。桌面 AMD64 另有 [默认 v3、兼容 v1 的指令集差异](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/setup.dart#L277-L297)。

FlClash 的 [桌面构建配置](build_config.yaml) 使用 `with_gvisor`。第一组控制实验只增加 `with_low_memory`，保留 gVisor、业务协议和其他参数。不要照抄 Bettbox 的功能裁剪。TUN 栈、CPU 指令集或订阅支持不一致时，结果须单列。

两个代码树都提供以下缓冲常量。对照 [FlClash 标准配置](https://github.com/chen08209/Clash.Meta/blob/fea29264f541cba170bb8b7dda84697aa1dbcc3b/common/pool/buffer_standard.go)、[低内存配置](https://github.com/chen08209/Clash.Meta/blob/fea29264f541cba170bb8b7dda84697aa1dbcc3b/common/pool/buffer_low_memory.go) 和 [Bettbox 缓冲池](https://github.com/appshubcc/Bettbox/tree/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/Clash.Meta/common/pool)。

| 常量 | 标准 | 低内存 | 需要检查 |
| --- | ---: | ---: | --- |
| RelayBufferSize | 32 KiB | 16 KiB | 仅影响引用该常量的路径，观察吞吐和 CPU |
| UDPBufferSize | 16 KiB | 8 KiB | 大报文、QUIC、视频和实际 TUN MTU 下的丢包与截断 |

这些是单个缓冲区的容量，不能直接换算进程内存降幅。隔离副本在 macOS ARM64、Go 1.27.0 运行下列检查，4 个顶层用例通过，覆盖 CF 采样排序、保护前缀优先级、缺失标记拒绝和 Android 监听器例外。复现前按 [交接文档](HANDOFF-WIN-CROSS.md) 准备子模块和 CA 文件。

```bash
cd core
CGO_ENABLED=0 go test -count=1 -tags=with_gvisor,with_low_memory \
  -run '^Test(SampleCfSubnetsAndRegionSorting|ProtectedProfileRulesPrecedeApplicationAndPortOverrides|ManagedProfileRequiresFreshProtectedPrefix|ManagedAndroidOverrideExcludesRuleListener)$' .
```

### 2. 真正的转发算法有差别

[FlClash 锁定内核](https://github.com/chen08209/Clash.Meta/blob/fea29264f541cba170bb8b7dda84697aa1dbcc3b/common/net/sing.go#L69-L95) 对双向转发调用 `bufio.Copy`。[Bettbox](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/Clash.Meta/common/net/sing.go#L69-L95) 调用自己的 `RelayCopy`。其 [转发配置](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/Clash.Meta/common/net/patch_relay.go#L17-L48) 在低内存模式下使用 2 KiB 小缓冲、16 KiB 突发缓冲和 2 MiB 突发预算，标准模式分别为 4 KiB、32 KiB、8 MiB。这一预算只约束该机制管理的突发缓冲。

因此，单加编译标签不能复现全部优化。若大量空闲连接时差异最大，应优先对照转发层。若改动该层，还要验证半关闭、错误退出、流量计数、连接释放和长连接吞吐。不要直接替换整个 Mihomo 目录，FlClash 还依赖 [拨号统计覆盖](core/cmd/dialoverlay/main.go) 和特定的配置合并行为。

### 3. 退后台后的调度与回收

[Bettbox 的全局任务](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/lib/state/global_tasks.dart#L59-L203) 在进入后台时暂停渲染和仪表盘刷新，macOS 开启托盘速率时保留所需更新。后台 30 秒请求内核回收，Android 180 秒、桌面 300 秒后启动进一步清理。恢复前台会取消延时任务。其 [Windows 实现](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/lib/common/system/windows.dart#L116-L132) 还主动收缩当前进程工作集。

FlClash 已经有 [可见性判断](lib/manager/app_manager.dart#L76)、[流量刷新和托盘例外](lib/providers/actions/setup.dart#L64)、[页面轮询保护](lib/widgets/active_polling.dart)、[CF 前台约束](lib/my_plan/cf_auto_selection.dart) 和 [载入后内核回收](core/lifecycle.go#L109)。优先查后台仍在运行的任务、缓存留存和唤醒次数。不要再加一套重复巡检定时器。Windows 同时记录专用提交内存和工作集，避免将工作集缩小直接解释为分配减少。测试回前台的卡顿及重新加载成本。

### 4. 配置、休眠与恢复

Bettbox 的 [配置载入逻辑](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/common.go#L441-L598) 会从长期保留的原始配置副本中移除代理和代理组字段，并短期缓存预处理结果。是否节省总内存取决于其他引用的生命周期。其 [Android 休眠模块](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/android/app/src/main/kotlin/com/appshub/bettbox/modules/SuspendModule.kt) 提供可选的挂起路径。评估时单列休眠开关，观察锁屏后长连接、消息到达与解锁后的首次请求。未开启的功能不能计入默认表现。

## 真正替换客户端要迁移什么

当前基线的 [lib/my_plan](lib/my_plan) 有 56 个受版本控制的文件，约 3.68 万行，另有 [28 个测试文件](test/my_plan)。按 my_plan 导入和 MyPlan 标识搜索，目录外还有 22 个命中文件，含生成文件。此数字只表示迁移范围，不直接估算工时。

| 迁移对象 | 复用判断 | 首个验收条件 |
| --- | --- | --- |
| 云端模型、账户、设备信任 | 先分离 [API](lib/my_plan/api.dart)、[设备信任](lib/my_plan/device_trust.dart) 与宿主状态 | 合成账号登录、撤权、退出后清理一致，不复制现有用户凭据 |
| 导图、列表、普通与进阶线路 | [偏好模型](lib/my_plan/route_preferences.dart) 有复用价值，页面、状态订阅和导航需适配 | 同一草稿切换视图不丢失，策略修订冲突可恢复，授权候选正确 |
| 订阅应用、普通配置、临时全局、直连端口 | **最高风险**。FlClash 从 [原始文件读取保护前缀](core/profile_base.go#L225-L249)，Bettbox 有独立的 [profile 管线](https://github.com/appshubcc/Bettbox/tree/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/profile)，未找到等价的 Horizon 标记处理 | 对照最终生效配置与实际命中。缺失标记阻止应用，用户覆盖不能抢到强制规则前面，非受管配置不受影响 |
| CF、分方向 XHTTP、DNS 与隐私 | Bettbox 有 [VLESS/XHTTP 实现](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/core/Clash.Meta/adapter/outbound/vless.go)，仍需逐项验证上下行参数、探测结果和反馈 | 固定入口、特殊出口、上下行覆盖、故障回退、IPv4/IPv6、上游校验不可达和重复巡检均通过 |
| 本机、升级与安装身份 | [Bettbox 身份](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/lib/common/identity.dart)、服务名、数据目录、[更新器](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/lib/common/updater.dart) 需与 [Horizon 更新桥](lib/my_plan/update_bridge.dart) 重新衔接 | 实验包隔离，旧版仍可启动。验证升级、卸载、权限及回退前不覆盖原客户端 |
| 构建与长期维护 | 两仓均含 GPLv3 许可文本。另核对原生依赖、资源、署名、商标和发行签名安排 | 保留来源记录。Bettbox 的 [Windows 构建](https://github.com/appshubcc/Bettbox/blob/fcc1df4ec1de218a6ab9f0bda739e683fa289b50/.github/workflows/build.yaml#L58-L83) 仍依赖 Windows 主机，替换客户端不能自动解决交叉编译 |

## 最小对照实验

**先用同一台 Mac 做第一轮。** A 为当前 FlClash，B 仅增加低内存标签，C 为 Bettbox 默认版，D 为 Bettbox Standard。将普通配置作为四组共同基线，在 A、B 单独开启 Horizon 再测一次，量出接入层的增量。C、D 缺少相同协议或 TUN 栈时标记不可比。四组均用同架构 Release 版本，记录实际内核、构建标签、托盘速率、日志等级、DNS、规则集和连接负载。每次仅运行一组，关闭调试器，使用隔离测试配置和可重复流量源。

| 场景 | 采样点 | 关键指标 |
| --- | --- | --- |
| 冷启动、载入同一订阅 | 首屏、首次成功请求、稳定 2 分钟 | 可交互时间、首请求延迟、峰值内存 |
| 前台仪表盘和长连接 | 0、50、200 条连接，各保持 2 分钟 | 应用、Core、Helper 分进程占用及 CPU，按进程树核对 |
| 退到托盘 | 0、35、185、310、600 秒 | 稳态内存、CPU、唤醒次数、连接是否存活 |
| 恢复前台 | 连续隐藏和恢复 20 次 | 首帧、首请求 P95、残留内存趋势、后台任务是否重复 |
| 传输与刷新 | 固定大小下载、UDP/QUIC、大报文、连续 10 次订阅刷新 | 吞吐、丢包、CPU、峰值及回落时间、流量计数 |
| Android 补测 | 同一真机，前台、锁屏、低内存、解锁 | 全部相关进程的 PSS、耗电、推送到达、VPN 恢复时间 |

Mac 优先使用物理内存占用（physical footprint），分别列出应用和内核。RSS 可能重复统计共享页。Android 使用 PSS，Windows 同列 Private Bytes 和 Working Set。跨平台数字分别比较。每组做至少 3 轮并交换次序，报告各轮和中位数。P95 取重复事件样本，不能用三次启动推算。不能只截取后台清理刚结束的瞬时数值。

### 评审记录模板

| 方案 | 前台内存 | 后台 10 分钟内存 | 后台 CPU | 恢复 P95 | 下载吞吐 | 保护规则 | 状态 |
| --- | ---: | ---: | ---: | ---: | ---: | --- | --- |
| A 原版 | — | — | — | — | — | 待测 | 待测 |
| B 低内存 | — | — | — | — | — | 4 项相关 Go 用例通过 | 未测性能 |
| C Bettbox 默认 | — | — | — | — | — | 未接入 | 待测 |
| D Bettbox Standard | — | — | — | — | — | 未接入 | 待测 |

### 何时值得换

以下门槛是评估建议，未写入软件或工作流。若 B 已接近 Bettbox，保留 FlClash 并分别验证调度和转发优化。若 Bettbox 在同能力、同负载下相对优化后的 FlClash 仍可稳定减少至少 25% 的后台总内存，且吞吐下降不超过 5%、恢复 P95 增幅不超过 10%，再开展独立原型。若主要收益是耗电或交互延迟，应单列对应指标后再评审。

原型只打通合成登录、受管订阅、一个 AI 场景、一个下载场景、临时全局和一次恢复。先验证规则、权限、DNS 与升级安全，再测带完整接入后的内存。任何受限路径误放、更新身份冲突或连接恢复失败都应阻止替换。最终保留可回退的旧客户端，不改动 iOS 标准订阅和线上更新源。
