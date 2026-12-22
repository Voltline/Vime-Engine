# azooKey 下游差异

[文档首页](../README.md) · [实验方法](../Research/Methods.md) · [English](../en/Upstream/AzooKey.md)

[维护流程](Maintenance.md) · [SwiftPM 清单](../../Package.swift) · [解析锁](../../Package.resolved)

[2026-12-19 上游审查](Reviews/2026-12-19-azookey.md) 记录了数词、年号、学习文件、用户词前缀与默认词典的变更，以及独立替换词典的对照结果。macOS 回放与 XCTest 会检查资源包内的 Contents/Resources 和平铺目录，并通过真实汉字转换验证词典加载。

2026-12-19 起 azooKey 源码放在仓库里：[Dependencies/AzooKey](../../Dependencies/AzooKey/UPSTREAM.md) 是上游 2ded571 的四个目标，`Package.swift` 直接编译它们，默认词典是固定到上游所锁提交的 git 子模块。这样 Vime 可以改转换器内部，例如读取混排前的整句。改动上游代码时在 UPSTREAM.md 的「Changes to upstream code」逐条登记原因和测试，升级时逐条迁移。Upstream.lock 的 source_revision 记录导入基点，upstream_diff.py --check 核对它与 UPSTREAM.md 一致。资源包改名为 `VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary`，AzooKeyResources 同时认旧名。Android 的 `scripts/sync_assets.sh` 仍在 `.build/checkouts` 里找词典，引擎更新到这一版后要改为读 `engine/Dependencies/AzooKey/Sources/KanaKanjiConverterModuleWithDefaultDictionary`。

| 上游变化 | Vime 对应位置 | 核对内容 |
|---|---|---|
| 输入、读音与文节 | [KeyboardSession](../../Sources/VimeCore/Input/KeyboardSession.swift) | 假名、罗马字、分段选词、连续退格 |
| 候选、预测与学习 | [JapaneseCandidateEngine](../../Sources/VimeCore/Candidates/Engine) | 词典证据、用户词、候选顺序、剩余组合 |
| 异步转换与模型 | [JapaneseCandidateWorker](../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateWorker.swift)、[V6](../../Sources/VimeCore/Models/JapaneseLanguageModelV6.swift) | 取消、过期回调、停顿生成、读音与普通双评分、da3d685 的同批提示词复用 |
| 字典与表情资源 | [AzooKeyResources](../../Sources/VimeCore/Candidates/Dictionary/AzooKeyResources.swift) | 资源目录、字典格式、iOS 键盘扩展链接及 Android 派生索引 |

升级时先核实 Swift 工具链、传递依赖、授权和 Android 可编译性。SwiftPM 的精确提交和解析锁必须一致。检查 Android 的 scripts/sync_assets.sh 及 build_kana_index.py 是否仍能生成词典和 KanaReading.bin。用日常读音验证确有汉字候选，例如输入「てんき」应能找到「天気」；只有假名回退时不要采信性能结果。Mac 命令行回放注意资源包的 Contents/Resources 层级。分别回放有左文和无左文、模型开关、学习关闭和允许学习的临时会话。
