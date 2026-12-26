# 宿主接入、资源与验证

[文档首页](README.md) · [输入流程](Architecture.md) · [C 接口](SessionABI.md) · [English](en/Integration.md)

开发 iOS 或 Android 客户端先看[版本接入](#客户端使用已发布版本)和[资源放置](#资源放置)。新宿主从[首个会话](#运行第一个会话)开始。遇到候选差异，按[验证与定位](#验证与定位)核查版本、输入状态和模型。

## 准备开发环境

[包清单](../Package.swift) 声明 Swift tools 6.0、iOS 18 和 macOS 15，`VimeCore` 使用 Swift 5 语言模式。下列命令在 macOS 上使用 Swift 6.4 工具链验证过。首次运行时 SwiftPM 需要下载 [Package.resolved](../Package.resolved) 锁定的外部依赖。

```sh
git clone -b dev https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift --version
swift test --disable-automatic-resolution -j 4
```

想单独验证某类功能，可在根目录运行 `swift test --filter CompositionTests` 或 `swift test --filter HostAPITests`。日常开发使用 `dev`，稳定版本使用 `main`。复现实验时记录 `git rev-parse HEAD`，分支名会随开发推进。

### 模块与依赖

| 名称 | 作用 | 在宿主中的位置 |
| --- | --- | --- |
| `VimeCore` | 会话、候选、学习、模型、设置、编辑协议、可复用的按键与符号逻辑 | 键盘与需要访问这些能力的 App 目标 |
| [VimeDictionary](../Sources/VimeDictionary/Dictionary.swift) | 引入 azooKey 默认词典资源 | iOS 由键盘扩展链接一份 |
| [VimeRime](../Dependencies/VimeRime/Package.swift) | 通过 `CRime` 暴露 Rime、OpenCC 等原生能力。子包还提供 `vime-rime-build` | 中文转换和读音查询 |
| [VimeSentencePiece](../Dependencies/VimeSentencePiece/Package.swift) | C++ 分词运行时与 C 接口 | 模型输入的分词与词元编号 |
| [AndroidSupport](../AndroidSupport/Package.swift) | 平台兼容模块和 `VimeMLRuntime` | Android 条件依赖。范围详见[兼容层说明](../AndroidSupport/Sources/AndroidShims/README.md) |

### 客户端使用已发布版本

iOS 的 `dev` 分支在 Xcode 工程中锁定远端 SwiftPM 提交。只开发客户端时，按 iOS 仓库说明恢复宿主资源，直接打开工程。以下示例使用已验证的历史提交。接入时将 revision 换成目标版本的完整提交号。

```swift
// Package.dependencies
.package(url: "https://github.com/Voltline/Vime-Engine.git",
         revision: "20a4b402e4195ecfac54604c7aa7c4ee0e16f64e")

// Target.dependencies
.product(name: "VimeCore", package: "Vime-Engine")
```

根清单直接声明原生目标。修改独立子包设置后，同步根清单并运行 `python3 .github/check_manifest.py`。iOS 的 `Scripts/prepare_engine.sh` 仅用于需要相邻源码的资源工具。切换引擎时运行 `python3 Scripts/engine_pin.py --update <完整提交号>`，再运行 `python3 Scripts/engine_pin.py`，核对 Packages/VimeEngine.revision、project.pbxproj 和 Package.resolved 三处一致。回退时用旧提交号运行同一命令。早于远端 SwiftPM 的版本需要同时还原当时的客户端工程。

Android 在 [Vime-Android](https://github.com/Voltline/Vime-Android/tree/dev) 获取匹配版本清单，按其 README 配置独立 AAR 密钥后执行以下命令。发布与解包都由 Android 仓库的脚本负责，GitHub 预发布挂在相应引擎提交下。

```sh
python3 scripts/engine_release.py fetch
./gradlew -PvimeEngineAar=locked :app:assembleDebug
```

升级与回退需一起切换 Android 版本清单、引擎提交、源码指纹和 JNI 代码。使用对应版本的密钥重新获取 AAR。

## 运行第一个会话

下面用韩语演示一次输入和退格。示例只收集预编辑变化，省略了真实输入框和候选界面。把它放到链接 `VimeCore` 的 Swift 目标，在主执行器调用 `replayHangul()`，预期依次得到 `["한글", "한그"]`。

```swift
import VimeCore

@MainActor
func replayHangul() -> [String] {
    let session: any KeyboardInputSession = KoreanInputSession()
    var frames: [String] = []
    let host = KeyboardHostConnection(
        setMarkedText: { text, _ in frames.append(text) },
        unmarkText: {},
        insertText: { _ in },
        deleteBackward: {}
    )

    func apply(_ edits: [KeyboardEdit]) {
        host.apply(edits, preedit: session.markedText)
        if !edits.isEmpty { session.didApplyEdits(edits) }
    }

    apply(session.type("ㅎㅏㄴㄱㅡㄹ"))
    apply(session.backspace())
    return frames
}
```

这两个按键操作均可返回空编辑。`host.apply(_:preedit:)` 仍然会更新标记文本。实际宿主需将四个闭包连接到输入框，按需要提供移动光标、行删除和撤销锚点。示例中的空闭包只适用于这段未上屏的输入。

### 扩展到真实键盘

1. **创建会话**。中文使用 `ChineseInputSession.bundled()`，返回 `nil` 时先检查 `RimeData.bundle`。日语可用 `KeyboardSession(asynchronousCandidates: true, memoryDirectoryURL: directory, permitsLearning: allowed)`。韩语使用 `KoreanInputSession()`。不同会话的公开初始化参数不同。
2. **绑定文档**。在主执行器设置 `leftContextProvider`，需要验证学习反馈时提供 `learningContextProvider`。按用户偏好配置语言、布局、排序与联想，再调用 `prepareForInput()`。输入框拒绝提供上下文时保留未知状态，避免把未知的上下文当作确认上屏的证据。
3. **处理两条输出路径**。按键方法返回的编辑立即按序执行。`onCommittedEdits` 接收后到的批次，核对会话身份和 `hostEpoch` 后走同一个执行函数。应用非空编辑后调用 `didApplyEdits(_:)`。应用前缀提交时，将剩余 `markedText` 和编辑一起交给 [KeyboardHostConnection](../Sources/VimeCore/Host/KeyboardHostConnection.swift)，避免一次延迟到达的取消标记操作把新后缀提交两遍。
4. **刷新候选**。每次操作后读取预编辑和候选。`onCandidatesChange` 也会通知异步更新。`publishesCandidatesSynchronously` 为真时，同一轮按键内可能已经回调，可合并界面刷新。点选时只把按钮所持有的 `selectionToken` 交给 `chooseCandidate(_:)`。列表过期或令牌缺失时等待新结果。
5. **更换上下文**。切换会话时解除旧回调。新输入框开始时使用 `reset(preservingContext: false)` 隔离上下文。外部光标或文档变更可通过 `didApplyEdits([])` 通知会话。离开某语言时调用 `releaseLanguageModels()`，资源空闲时用 `releaseInactiveResources()`，内存警告走 `handleMemoryPressure()`。

## 资源放置

启动顺序会影响资源定位。[KeyboardResourceBundle](../Sources/VimeCore/Input/KeyboardResourceBundle.swift) 将 `keyboardResources` 缓存在静态属性中。Android 应先配置路径，再访问词库或创建会话。iOS 主包含 `KoreanLexicon.bin` 时直接使用主包，否则尝试寻找内嵌的 `VimeKeyboard.appex`，最后回到主包。

| 能力 | 关键资源或配置 | 缺失时先查 |
| --- | --- | --- |
| 中文方案、读音与简繁转换 | `RimeData.bundle`，含配套的已编译方案、词典和转换数据 | `RimeEngine.bundledData` 是否能定位目录。若全拼可用而某个布局异常，检查该布局的方案有没有随包发布 |
| 日语转换 | `VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary.bundle`（旧名 `AzooKeyKanaKanjiConverter_…` 也认） 中的 `Dictionary` 与 `EmojiDictionary` | [AzooKeyResources](../Sources/VimeCore/Candidates/Dictionary/AzooKeyResources.swift) 查找的包名、大小写和实际嵌入目标 |
| 韩语、滑行与英文补全 | `KoreanLexicon.bin`、`EnglishGlideLexicon.txt`、`PinyinGlideLexicon.txt` | 资源目录、词库映射和异步预热是否完成 |
| 智能排序 | 中文 `VimeChineseTokenizerV1.model`、日语 `VimeJapaneseTokenizerV6.model` 及对应的模型和索引 | 模型与分词器的配套版本、内存压力状态和首轮预算 |
| 个性化与过滤 | 可写的用户目录、`LearningExclusions.bin`、各语言的预测屏蔽表 | 输入框是否允许学习、当前区域策略、用户目录与共享容器是否可写 |

### iOS

在 Xcode 添加本地包。App 和键盘扩展分别链接 `VimeCore`，扩展另链接 `VimeDictionary`。预编译词库和模型由扩展携带。小型资源通过 `Bundle.sharedResources` 从各目标主包读取。App Group 的权限、数据目录和系统文本代理由宿主配置。

中文 App 与扩展各自使用自己的 Rime 用户目录。App 发起的用户词典变更通过待处理文件交给键盘合并。排查导词后未出现候选时，分别检查导入记录、合并时点、当前方案和个人排序数据。

### Android

[EngineHost](../Sources/VimeCore/Android/EngineHost.swift) 在 `os(Android)` 下编译。[HostABI](../Sources/VimeCore/Android/HostABI.swift) 提供版本化 C 入口。客户端负责 JNI、动态库打包、资源解包和主线程调度。默认构建使用锁定的加密 AAR。仅在源码联调时选择 `source` 模式，并通过 `VIME_ENGINE_PATH` 指定本地引擎包。以下命令从两个仓库的共同父目录执行。

```sh
export ORG_GRADLE_PROJECT_vimeEngineAar=source
export VIME_ENGINE_PATH="$PWD/Vime-Engine"
cd Vime-Android
python3 scripts/verify_engine.py
python3 -B -m unittest discover -s scripts
```

指纹覆盖引擎构建文件。指纹计算排除根目录 `.github`、文档、测试、构建缓存和 SwiftPM 锁文件等。复现两端差异还需对比各宿主的依赖解析结果与资源清单。更新锁定值前先审阅实际差异。

**调用顺序**

1. 解包资源后检查 `vime_v1_version() == 1`，调用 `vime_v1_host_start`。包内执行 `EngineHost.configure(data:resources:cache:)`。三个参数分别指向持久数据、资源包和缓存目录。Android 模型在各自的 `.mlmodelc` 目录下读取 `model.vimeml`。
2. 启动函数在主执行器创建 `EngineHost`，绑定 `onUpdate`。后续 JNI 调用统一发送到 `vime_v1_host_send`。按输入框设置 `setPrivateInput(_:)`，再设置语言与布局。`startInput()` 清空上一输入框的左侧上下文，重置会话并预热。随后根据当前光标更新 `setLeftContext(_:)`。
3. `setMode(language:layout:)` 的语言编码为中文 0、日语 1、韩语 2。中文布局 0 至 7 依次为全拼、九宫格、双拼、注音、仓颉、速成、五笔、粤拼。日语和韩语传入布局 0。
4. 同步返回值和 `onUpdate` 都可能携带编辑。按到达顺序将编辑交给输入框，并刷新预编辑。只合并纯展示更新。外部光标变化用 `hostChanged()` 通知。

**常用 JSON 字段**

| 字段 | 解释 |
| --- | --- |
| `edits` | 有序数组。`{"insert":"你"}` 插入文本，`{"delete":1}` 删除，`{"return":true}` 执行回车，`{"move":-1}` 水平移动。成对插入拆成插入与回移。当前编码器省略垂直移动分量和整行删除、撤销指令 |
| `composing`、`preedit` | 是否正在组词，以及要显示的标记文本。即使编辑数组为空也要更新 |
| `candidates` | 横栏经过过滤后最多取 60 项。每项包含 `text`，可附带 `note`、`ruby`、`correction`、`suggestion`、`late` |
| `stale` | 为真时列表仍属于前一轮输入，暂停点击直到收到最新结果 |
| `syllables`、`syllable`、`correctedSyllables` | 中文音节列表、当前项和纠错项。用 `chooseSyllable(_:)` 选择，刷新时同步更新选中背景与文字 |
| `language`、`mode`、`traditional`、`space`、`enter` | 当前会话和按键展示状态，部分字段仅在特定模式存在 |

横栏使用 `select(_:exposure:)`。`exposure` 默认留空。候选栏在同一输入框内静止满 300 ms 后，可传 `{"visible":[完整可见的序号]}`，供「减少纠错干扰」判断用户是否看见了纠错。控制命令 `select` 同样接受这个参数，返回值相同。展开后调用 [setExpanded(true) 与 expandedCandidates(limit:)](../Sources/VimeCore/Android/EngineHost+Keyboard.swift)，再用 `selectExpanded(_:)` 选择。两处分别缓存令牌。展开查询每次从位置 0 取指定上限，客户端增加上限时应替换已显示的结果。异步刷新发生后不要把旧格子的下标套到新列表上。

**个性化选项**

三个开关通过 `setPreferences` 的 `bool` 传入，默认关闭：`vime.personalization.spelling`、`vime.personalization.corrections`、`vime.personalization.semantic`。隐私输入框内不学习也不使用。控制命令 `personalization` 可在设置页的线程调用，不需要键盘在运行：

| 参数 | 返回 |
| --- | --- |
| `{"op":"stats"}` | `{"counts":{名称:整数}}`，名称见 [PersonalizationMetrics](../Sources/VimeCore/Personalization/PersonalizationMetrics.swift) |
| `{"op":"clearInterest"}` | `{"ok":true}`，只清除兴趣方向 |

失败时返回 `{"error":"personalization"}`。

Android 的 `UserDefaults` 不写入磁盘。拼写习惯、兴趣方向、清除请求和待删的日语词保存在数据目录的 `container/LearningState.plist`，设置仍由客户端每次启动时传入。键盘收起时要调用 `releaseInactiveResources`，最后一次上屏才会计入学习。

## 中文全拼滑行

在键盘扩展中加入 `PinyinGlideLexicon.txt`。使用 iOS 仓库的 `Scripts/build_pinyin_glide_lexicon.py --cache <缓存目录> <输出文件>` 从固定版本的公开词典生成。每行只有无声调拼音、制表符和频率代价。相同拼法只保留一条，汉字和同音顺序仍来自 Rime 与会话排序。

宿主检查滑行开关和 `ChineseInputSession.acceptsPinyinGlide`，按下后在后台读取 `GlideLexicon.pinyin.count` 预热。抬手时将字母中心和轨迹换到同一坐标系，调用 `glidePinyin(_:layout:)`。通过常规的 `onCandidatesChange` 更新标记文本与候选，通过 `onCommittedEdits` 接收上屏结果。内存紧张时调用 `GlideLexicon.pinyin.release()`。

每次滑行追加一个词，空格选首选，退格撤回末次滑行。简拼继续点按。滑行队列按抬手顺序解码，输入变化会取消待处理的结果。词表与语言模型均在设备本地使用，不记录轨迹。

## 验证与定位

| 层级 | 运行方式 | 可验证内容 |
| --- | --- | --- |
| 独立包 | 根目录 `swift test` | [组字与词表](../Tests/VimeCoreTests/CompositionTests.swift)、[公开接口](../Tests/VimeCoreTests/HostAPITests.swift)。覆盖注音映射、韩语退格、英文预热、自定义键盘文件、符号和计算 |
| 原生中文 | 下方的 `VimeRime` 子包测试 | 真实词库、方案、容错和原生接口。导出与计时测试分别通过 `VIME_DUMP` 与 `VIME_TIME` 启用 |
| 宿主 | 客户端的模拟器和设备测试 | 标记文本、选区、资源交付、按键到显示的耗时、后台切换、内存与学习持久化 |

从引擎仓库根目录执行以下命令。示例假定相邻的 iOS 检出已包含预编译词库。

```sh
export VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle"
test -d "$VIME_RIME_DATA" && swift test --package-path Dependencies/VimeRime
```

[Swift tests](../.github/workflows/tests.yml) 在推送到 `dev`、面向 `dev` 或 `main` 的拉取请求和手动触发时运行独立包测试。原生子包与客户端测试需要另行运行。跟进 Rime 或 azooKey 时先读[上游交接手册](Upstream/Maintenance.md)。原生依赖的来源见 [Rime 来源与补丁](../Dependencies/VimeRime/UPSTREAM.md)和 [SentencePiece 来源](../Dependencies/VimeSentencePiece/UPSTREAM.md)。目前 `Scripts/vendor_rime.py` 等资源工具位于 iOS 仓库。

### 同一串按键在两端结果不同

先找**第一个发生差异的按键**，保留这一轮和上一轮的状态。用构造的样例文本复现，可以避免收集真实输入框内容。

1. 固定引擎提交、依赖锁、方案和词库版本。记录布局、简繁、模糊音、左右文、模型开关、学习状态、时区与区域。先用空学习目录，再用相同的人工学习样例复测。
2. 对比每次按键后的 `raw`、`composition`、`markedText` 和已提交编辑。若此处已经不同，先查按键映射、组合边界和宿主回写。
3. 关闭模型并对比词典原始候选、消费范围和过滤后的集合。缺词优先查词库和方案。同字不同范围要分开记录。
4. 打开模型，分别采集首屏和稳定列表。记录首选、前五集合、前五顺序、模型是否实际参与、候选被取消的时间点。区分冷启动、预热后和内存压力恢复三种状态。
5. 选中相同来源和消费范围的候选，比较编辑序列、后缀、下一轮联想及重启后的偏好。若只有显示不同，检查宿主分页、过滤与异步覆盖顺序。

[KeyboardPerformance](../Sources/VimeCore/Diagnostics/KeyboardPerformance.swift) 定义了候选排队、计算、发布和界面可交互等阶段。统计时分开报告取消请求与成功发布的请求。[ChineseEvaluation](../Sources/VimeCore/Diagnostics/ChineseEvaluation.swift) 仅在 iOS 且启用 `VIME_EVAL` 的构建中提供，测评传输和界面由客户端负责。
