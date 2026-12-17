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

### M5.1 独立构建验证

2026-12-17，iOS `83aa5be9` 与 Android `5445766` 同步到引擎 `20a4b40`。提供 RimeData 与两份模型后，23 项引擎测试全部通过。

- Android 通过 `python3 scripts/package_engine.py` 组装 arm64 AAR。JNI 和资源组装仍由 Android 仓库维护。客户端以 `-PvimeEngineAar=<绝对路径>` 选择包，未指定时沿用源码入口。独立目录中使用缓存的 Gradle 依赖离线构建 Debug APK，25 项单测通过。核对 3,492 个引擎文件和 52 个宿主资源。首次试验发现许可与隐私文件遗漏，已修正任务依赖并增加包内容检查。错误引擎指纹会阻止构建。
- 只读 Android 模拟器的独立测试应用通过 70 项检查，20 组既有 iOS 参考样本的首选和前五顺序一致。本次约 129 MiB 的本地 AAR 摘要为 `1c169bd3b2cd236f7d5dbac0bea779b64d489bef3118ab606029a9057054dc78`。重建时资源时间戳会改变，分发须使用对应产物的摘要。
- iOS 通过 GitHub 远端 SwiftPM 固定完整提交号。根清单将三个嵌套包的源码声明为包内目标，[检查脚本](../.github/check_manifest.py) 核对九个目标和独立清单。单独导出客户端并补齐受保护资源后，Xcode 解析远端依赖并完成无签名 Release 构建。扩展包含 RimeData、默认日语词典和两份模型，主应用未重复嵌入。常规构建无需相邻源码，重建词典等工具仍可用 `Scripts/prepare_engine.sh`。
- iOS 运行 `python3 Scripts/engine_pin.py` 核对工程、解析锁和资源版本。升级用 `--update <完整提交号>`。Android 一起更新 revision 和源码指纹，重新制包和回放。

### M5.2 回放与版本切换

2026-12-17，M5 验收完成。客户端继续锁定引擎 `20a4b40`。iOS `fabfa79a`，Android `f5470de`。工作分支仍为 `shared-engine`。

- [iOS 模拟器回放](M5Replay.md) 143 项通过、4 项按配置跳过。中文和日语各 125 条模型参考用例的统计和差异记录与 M4 一致。
- iOS 在同一构建目录用远端 SwiftPM 从 `20a4b40` 升到 `715219a`，回退到 `20a4b40`，再升级到 `715219a`。每轮核对实际检出并完成无签名 Release 构建。两个提交仅文档不同，验证范围是版本解析与构建。解析失败或锁未更新的两项恢复测试通过。
- Android 在同一干净工程按 `cc56f41 → 20a4b40 → cc56f41 → 20a4b40` 切换两个本地 AAR。每次构建都核对 APK 中 3,492 个引擎文件及 52 个客户端文件。旧版早于首次加密发布。两端均未测试已安装应用的用户数据降级。

### M5.3 加密分发

[首个 Android 引擎预发布](https://github.com/Voltline/Vime-Engine/releases/tag/android-engine-20a4b402e419-42580e0f3999) 附带加密 AAR 和 [Android 版本清单](https://github.com/Voltline/Vime-Android/blob/f5470de/engine/AndroidRelease.json)。加密包为 118,420,305 字节。构建机运行 [发布脚本](https://github.com/Voltline/Vime-Android/blob/f5470de/scripts/engine_release.py) 自动制包和验包，提交清单后显式执行 publish。密钥由维护者单独保管。错误密钥、篡改密文及摘要不符均被拒绝。

发布后在另一个干净工程中执行 fetch，从 GitHub 下载并解密，按版本清单锁定 AAR。使用缓存的 Gradle 依赖离线构建 Debug APK，25 项测试全部通过，3,492 个引擎文件和 52 个宿主文件逐个校验一致。授权开发者的操作见[接入指南](Integration.md)。

## M6 · 开发主线迁移

迁移前的 dev 提交分别为 Vime-Engine `3ec913a`、iOS `b36db32b` 和 Android `d6b8604`。两端保留经过回放的引擎版本 `20a4b40`。开发主线接收引擎改动后，客户端按需升级，避免构建时跟随分支漂移。旧实验分支保留。

iOS 的 Core ML 缓存清理和测试已迁至 VimeCore。Android 默认消费锁定的 AAR，源码联调显式选择 source。具体命令见两端 README。若需整体回退，先在受影响的客户端通过 PR 撤销迁移合并，恢复原有工程与资源流程。单独回退引擎版本时按[接入指南](Integration.md)同步版本和资源。保留已发布的引擎提交和制品，避免破坏其他版本。

## M7 · 九宫格专用解码验证

2026-12-17 登记，本轮隔离验证已完成。用两个工作日判断九宫格是否值得单独实现数字到音节的解析。以 `dev` 的 `3a1f0aa` 为行为基线。保留 Rime 的词典、用户学习、Poet 组句和现有模型排序。通用解码生命周期改造继续搁置，VimeML 和客户端不在本轮范围内。

### 第一天 · 找出可以省掉的计算

- [x] 对照 [NineKeyPinyin](../Sources/VimeCore/Chinese/NineKeyPinyin.swift)、[RimeEngine](../Sources/VimeCore/Chinese/RimeEngine.swift) 和已编译的 vime_t9 方案，画出数字、音节锁定和候选选择的调用顺序。核对旧自研分支 `feat/native-engine` 在 `6bdb613` 的 `Native/src/session.cpp` 和词典查询，记录可复用算法及对旧词典格式的依赖。
- [x] 复跑 [M4.12](M4Performance.md) 的 24 条轨迹，按输入、退格分别记录构图、查词、组句和宿主耗时。单列 2～4 位纯数字简拼的改写查询与恢复原输入成本。Rime 已有数字拼写索引，不能把它当作逐字母穷举来估算收益。
- [x] 固定第二天的独立样本及验收口径。覆盖短简拼、同码多读、长句、9 到 10 键的简拼规则切换、锁定与撤销、部分选词、中间编辑。若耗时主要来自额外查询，先验证消除重复查询能否解决问题。

### 第二天 · 隔离原型与取舍

- [x] 只验证一个最小改动。若构图占主要成本，试用专用数字音节解析，向原查词和组句流程提供等价的读音路径。若简拼二次查询占主要成本，优先尝试同一次解码返回正常路径和逐键简拼结果。若两者都不显著，记录证据后停止。
- [x] 运行 [T9Tests](../Dependencies/VimeRime/Tests/CRimeTests/T9Tests.swift) 和逐键对照。关闭模型检查预编辑、光标、可选音节、有序候选、消费长度、选词上屏和学习结果。保留现有简拼插入位置、数量、去重、纠错及排序规则。开启模型时分开记录首次可选和停顿后的结果。
- [x] 同设备、同资源、Release 交错测量至少三轮，比较逐键 P95、每条累计耗时和峰值内存，单列短串与长串。若行为差异未解释，或独立样本的收益无法重复，保留原实现。若瓶颈在词典搜索，只登记下一步的证据，不自动扩大到专用词典或完整内核。

交付一份继续或搁置的结论，附可复现命令、差异和资源代价。原型默认隔离，采纳时补充[上游差异地图](Upstream/Rime.md)及回退路径。

**本轮决定**　保留简拼辅助查询原型供真机评估，暂停独立解码器。原 24 条轨迹中，构图约占输入时间 6%。辅助会话省去主会话的恢复解码后，2–4 位输入 P95 从 2.77 降至 1.99 ms，独立 16 条从 1.92 降至 1.34 ms。原组整体输入累计改善约 3%，进程峰值中位数增加 0.75 MiB。编辑、学习与模型回放通过，原型未接入产品。详见 [M7 九宫格验证](M7NineKey.md)。

**2026-12-17 暂停 M7。** 已单独修复九宫格长输入丢失读音的问题。验证结果、客户端接入状态和恢复点见 [M7 暂停记录](M7NineKey.md#暂停点与长输入修复)。
