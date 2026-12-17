# 共享引擎 M0–M5

本轮把两个客户端正在使用的转换会话独立成 Swift 包。中文保留 Rime，日语保留 azooKey，韩语保留 Swift 组字。英文滑行分类和词表放在引擎内，系统补全、输入框和交互留给宿主。全自研试验保存在 `feat/native-engine`。

## M0 · 建立基线

iOS 采用 `d9e740fd`，Android 采用 `d6b8604`，引擎从 `3ec913a` 补齐两端在早期拆包后增加的逻辑。三个仓库统一在 `shared-engine` 分支持续开发。阶段用提交和客户端锁定的引擎版本区分。

在 iOS 的基线与拆分工作树各运行一次相同的 `ChineseLongInputBudgetTests` 与 `KeyboardBudgetTests`。基线要单独复制新增的长输入测试。通过 `Scripts/test.sh` 交由 simlease 分配模拟器。长输入场景逐键输入 55 键和 60 键的日常句子，每次都退格到空，等当前按键结果送达才进行下一步。每种操作各 115 次。

| 模拟器 Debug 指标 | dev | 拆分版 |
| --- | ---: | ---: |
| 中文输入同步调用 P95，ms | 0.038 | 0.037 |
| 中文退格同步调用 P95，ms | 0.020 | 0.019 |
| 日语按键到候选回调 P50，ms | 61.7 | 61.4 |
| 日语按键到候选回调 P95，ms | 65.6 | 63.6 |
| 日语热身后再跑 120 轮的物理内存增长，MiB | 5.7 | 1.1 |

中文计时只含主线程提交事件，不含 Rime 异步响应和界面绘制。日语取自项目已有预算测试。两次运行时机器还有其他任务，单次结果仅用于排查明显退化。键盘扩展在真机上的峰值内存和实际输入延迟需另测。

## M1 · 共享包

- `VimeCore` 持有会话、模型调度、个性化、资源定位及通用设置。`VimeDictionary` 让 iOS 扩展单独引入日语词典。
- 新增的 Rime 光标接口、拼音中间编辑、繁体转换、工具栏存档、平板触点校准，以及 Android 的光标和分步删除均在共享版本内。语言转换、候选顺序和学习策略沿用 dev。
- 在引擎根目录执行 `swift test`。设置 `VIME_RIME_DATA` 指向 iOS 的 `Shared/Resources/RimeData.bundle`，执行 `swift test --package-path Dependencies/VimeRime`。
- 本轮独立包 8 项通过。CRime 首次并行构建时九宫格最慢单键 124 ms，超过 100 ms 限制。复跑 29 项通过，3 项导出或计时测试按配置跳过。另跑三轮 `T9Tests/testSpeed` 全部通过，阈值未变。

## M2 · 两端直接引用

按同级目录放置 `Vime-Engine`、`Vime`、`Vime-Android`。两个客户端的 `VimeEngine.revision` 应指向同一 Git 提交，分别位于 iOS 的 `Packages` 和 Android 的 `engine`。本地联调先准备引擎检出。远端构建前必须先发布该引擎提交。

- iOS 运行 `Scripts/prepare_engine.sh` 校验版本。Xcode 直接引用 `../Vime-Engine`。本地符号链接 `Packages/VimeEngine` 供资源脚本使用。模型、过滤表、键盘 UI 和系统文本代理归客户端。
- Android 运行 `scripts/build_engine.sh` 编译 Swift 包和 JNI，运行 `scripts/sync_assets.sh` 准备资源。Android 仓库保留 C 入口及 JNI，省去复制 Swift 源码和应用补丁。源码指纹与资源版本分开核验。
- 验收使用 iOS 的 `Scripts/test.sh --full`、Android 的 `./gradlew :app:testDebugUnitTest` 及 `scripts/test_device_parity.sh`。Android arm64 模拟器通过 68 个场景，20 组既有 iOS 样本的首选和前五顺序一致。样本不能证明全部输入等价。

M2 保留两端原有调用方式，未迁移到统一 C ABI，也未裁剪转换器。资源准备和接口见[接入指南](Integration.md)。

## M3 · 共享命令与 C 接口

两个键盘通过 `KeyboardInputSession.perform` 处理输入、退格、空格、回车、全部确认、原文插入、候选和音节选择。光标操作沿用可返回“不支持”的 `moveCaret`。iOS 在 Swift 内直接调用，Android JNI 经 `vime_v1_host_start` 与 `vime_v1_host_send` 连接包内宿主。按键、设置、学习、同步返回和后台候选更新都走同一个版本的接口。

[会话接口 v1](SessionABI.md) 对外提供相同的基础操作。C 客户端可以单独持有会话。Android 使用带上下文的宿主入口，保留 Kotlin 既有的 JSON 字段和回调时机。两种入口共用 Swift 输入会话实现。M2 的性能数据只作基线。

### M3 验收（2026-12-16）

带 Rime 资源的引擎测试 12 项通过，iOS 模拟器定向回归 71 项通过。Android 源码指纹测试 4 项、JVM 测试 25 项及 arm64 模拟器 70 个场景通过。新增场景覆盖 UTF-16 传输和拼音中间编辑。20 组对照样本的首选、前五集合与顺序均一致。Android 共享库已核对 v1 导出符号。

沿用 M0 的模拟器口径，中文输入和退格同步调用 P95 分别为 0.024 ms 和 0.012 ms，日语按键到候选回调 P95 为 63.4 ms。真机响应与键盘内存峰值未复测。

## M4 · 性能优化（开发收尾，待 iOS 真机验收）

以 M3 为行为基线、自研引擎为性能参照。先核对历史时延差距的测量口径，再按实际瓶颈裁剪计算。已完成 Rime 查表与组句、共享模型和 Android 推理优化。模型关闭、开启及节奏回放共 999 个热输入步骤与 M3 一致。高负载时仍存在模型超时引起的展示风险，[iOS 真机会话回放](M4Device.md)已完成，扩展绘制和长期缓存仍未验证。详见 [M4 计划](M4Performance.md)、[首轮测量](M4FirstRun.md)、[组句](M4Poet.md)及[模型与回归](M4Models.md)。

M4 在九宫格索引优化后冻结开发。两端锁定引擎 `cc56f41`，iOS `d92145a7`，Android `c7a8a33`。保留逐键模型评分和现有展示窗口，见[模型价值评估](M4ModelValue.md)。真机回放仅覆盖 iOS，Android 沿用模拟器与后端验证。九宫格更新后 Android 已核验源码指纹，尚未复跑该版模拟器。

## M5 · 客户端独立接入

目标是让两端从干净检出构建，无需开发者另行克隆引擎。保留源码联调。M4 的性能和候选策略保持冻结。

1. Android 本地 AAR 已验证。制包入口暂放在 Android 仓库，因为 JNI 与资源组装仍由客户端维护。使用锁定的 `cc56f41` 生成约 129 MiB 的 arm64 包。在无相邻引擎与 iOS 仓库的目录中，用已缓存的 Gradle 依赖离线构建 Debug APK，25 项单测通过。核对 3,492 个引擎文件和 52 个宿主资源，错误引擎指纹触发构建失败。运行时输入回放待测。
2. iOS 下一步验证 SwiftPM 远端消费。先处理包内本地路径依赖和编译参数，确认 App 与扩展分别引入所需词典，复查资源脚本对相邻源码的引用。
3. 两端通过独立构建和输入回放后，再确定发布渠道。固定引擎、客户端桥接、资源版本和整包摘要，验证旧版本回退后收尾。
