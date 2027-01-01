# librime 下游差异

[文档首页](../README.md) · [实验方法](../Research/Methods.md) · [English](../en/Upstream/Rime.md)

[维护流程](Maintenance.md) · [来源和许可证](../../Dependencies/VimeRime/UPSTREAM.md) · [源码](../../Dependencies/VimeRime/Sources/CRime/vendor/librime/src/rime)

Vime 维护精简后的源码树。允许改写内部结构、拆分模块、改变数据表示。迁移上游修复时，先从输入与预期行为定位对应模块。下表路径相对 librime 的 src/rime。

[2027-01-01 上游审查](Reviews/2027-01-01-rime.md) 已完成 `2bae6b59 → 4e056fe1`（1.19.2，109 个提交）的选择性移植：保留原 `source_revision`，新增 `LevelDb` 损坏自动加锁恢复与事务内 `pending` 点读表、`Transactional::transaction_id_` 与跨会话提交/撤销隔离、`ConcreteEngine::ProcessKey` 重初始化代际保护、`ConfigComponentBase` 互斥锁、`Prism` 空 `string_view` 防护、`private_mode` 跳过学习、`Schema::select_labels_` 缓存及 `Syllabifier` / `Corrector` / `TableTranslator` / `Menu` 热路径无分配优化。

[重复计算的优化](../Research/ModelScoring.md#减少计算)涉及桥接层 `Sources/CRime/Bridge.cc`。次会话只读预编辑文本和候选，依赖 Context::GetPreedit、HasMenu 和 Menu::GetCandidateAt。上游改动页面预取、预编辑或候选字段时，复跑 RimeSmokeTests.testLookupMatchesFullSnapshot。联想路径依赖 Table 的三层索引和最多两个追加音节的筛选条件。若放宽长度，需一起调整 Continuation 的后缀存储。

| 上游位置 | Vime 保留的行为 | 验证重点 |
|---|---|---|
| algo/spelling.h、algo/syllabifier.cc、gear/script_translator.cc、gear/translator_commons.h | 纠错来源追踪（`traceCorrections`） 按需重走同一次候选的音节图，区分拼写规则和运行时 corrector。来源位仅在内存生效 | 回溯时截断失败分支，核对已有菜单顺序、纠错边界和词典音节 ID。不得由追踪接口请求下一页 |
| dict/user_dictionary.cc、dict/table_db.cc、dict/user_db.cc | Bridge.cc 的备份通道保留本地学习来源，遵守 MarkImported 对单次导入的处理 | 单独运行 RimeImportedWordTests，核对单次学习、普通词库、重复恢复和更高本地次数 |
| translation.cc、translation.h | [译码候选单次查重](../Research/Decoding.md#已采用的改动)，保留首次出现的顺序 | 首次推进时登记首项，之后用插入结果跳过重复项。核对脚本和表码译码器，过滤前的文字须保持稳定 |
| gear/opencc.cc | 未整词命中时直接追加前缀转换结果，保留后续词典与整句回退 | 复测两套繁体方案、原文、候选顺序与上屏，见 RimeSmokeTests。转换后的同文合并仍由 Uniquifier 处理 |
| gear/uniquifier.cc | [按位置索引同文候选](../Research/Decoding.md#已采用的改动)，保留首次匹配和原有合并逻辑 | Menu 只追加，已发布位置的文字须保持稳定。若引入重排、删除或原地改字，先失效索引。复测 T9Tests 的 8、384 项边界及深页上屏 |
| gear/memory.cc | 学习过滤回调 | 禁学词、隐私会话、普通学习 |
| gear/script_translator.cc、script_translator.h | 纠错排序、整句学习条件。vime_t9 用候选读音显示未上屏输入，不受 spelling_hints 限制。九键在原简拼限制后仅保留能组成完整路径的边，断路回到原图。Apple 和显式启用 VIME_RIME_USE_DISPATCH 的 Swift Android 构建按拼读宽度调度组句系统词查询，独立 NDK 构建保持串行。GetPreeditString 依 DFS 深度保存回溯长度，8 个音节以内用局部数组，超过后按匹配音节数分配 | 混拼、合理原输入、重启后用户词。T9Tests 用 8 和 64 音节配置检查长串输入、退格和选词，其他方案沿用原提示上限。核对系统词典并发只读、用户词串行、每行单写及 Poet 汇合顺序。RimeSmokeTests 覆盖 8、9 音节边界退格、重输和上屏 |
| dict/level_db.cc、user_db.cc、user_dictionary.cc | 复用读取缓冲，按字段解析，已排序缓存免排，复用待写入键 | 3 万条用户词从启动到首屏约由 55–57 ms 降到 40–41 ms。保留数值转换、乱序回退、共享事务、撤销与导出格式 |
| dict/dictionary.cc | 长词第三音节以后的拼写惩罚、表查找首选顺序 | 长词、简拼、同分次序 |
| dict/table.cc、table.h、dictionary.cc、dictionary.h | b7e129f 减少未命中后的重复查找和复制。后续按较小集合求拼读与词典子节点的交集。只在九键主词典启用二级子节点偏移表，重新加载时失效。搜索状态内联保存三级前缀，命中节点同时用于取词和下探，九键密集拼读索引只在单次查询内存活 | 确认两侧仍按音节 ID 唯一递增，同音、多音、空前缀节点与退格顺序见 T9Tests 和 [M7 回放](../Research/Decoding.md)。变更词典映射生命周期时检查偏移表与主表是否仍配对。若调整索引深度，同步复核 Descend、MakeCode 和 TableIndexCode 的容量。Chunk 按终点为短匹配预留容量，长匹配借用与词条同寿命的映射尾码，Peek 时展开。升级时复测长词展开菜单和选词，保持 DictEntry 的独立编码与共享所有权 |
| gear/poet.cc | 74295b6 复用历史并跳过已无机会入选的路径。MakeSentences 每个位置的路径改为连续存储 | 前驱指针依赖起点升序和严格前向边。若改为回写已处理位置，须重新设计引用方式。复测长句切分、同分、退格和排名，见 [分配与生命周期](../Research/Decoding.md#使用时要记住的边界) |

## 候选生成与快照复用（基线 2271757）

- `gear/script_translator.cc` 在单个 ScriptTranslation 内只缓存上一组推导出的预编辑文本和拼读。完整编码、起止位置、实际匹配长度必须相同。保留候选已有注释，分别处理预测词匹配前缀和完整读音。若上游增加依赖候选文字、来源或上下文的格式规则，补足缓存键或旁路。纠错路径和音节边界仍独立计算。
- `dict/string_table.cc` 参考上游 [c9300d89](https://github.com/rime/librime/commit/c9300d89ca940b18c6c0392a6d35e7801dfbd1f9)，仅复用反向取词的线程局部 Agent。每次重新 set_query，MARISA 的 reverse_lookup_init 清空键缓冲，返回值独立复制。若引入可重入回调、借用返回值或更换 MARISA，重新检查。同一线程可保留最大缓冲至线程退出。
- 导入而未打过的用户词：`dict/vocabulary.h` 的 `DictEntry::imported` 由 `UserDictionary::MarkImported` 设置（tick 为 0 且次数不超过 1），权重固定为 `kImportedWeight`。`gear/script_translator.cc` 对这类词取消同长用户词优先，按权重和系统词比较；`Bridge.cc` 不把它标成 userPhrase。上游改动用户词优先、`CreateDictEntry` 或 `RecruitCacheEntry` 时，复跑 RimeImportedWordTests（需单独运行）。
- 重建会话前，Bridge.cc 只保存已选分段的输入、范围、菜单位置及原词文本，不保留候选或词库指针。恢复时核对范围和原词，只重放非末段。若上游调整 Segment::Close、Menu 或 Context::Select，复跑 RimeSmokeTests 与 RimeCompositionContinuityTests，确认不会提前上屏。
- `Bridge.cc` 保留 get_context、页码和提交处理。按索引从同一个 Menu 取出显示词、注释和原词属性，省去候选迭代器中转。跟踪上游 RimeCandidateListNext 和 rime_candidate_copy 的字段与过滤行为。用 T9Tests 的跨菜单快照用例检查所有权。
- 不引入 [a104ec6c](https://github.com/rime/librime/commit/a104ec6cafdb61a19f0e79707741733a0963c431) 的堆归并。仅移植堆排序和推进逻辑的原型改变了部分同分顺序。迭代器复制及 Skip 缓存问题应另行验证，本次未改。详见[对照记录](../Research/Decoding.md#放弃的方案)。

## 上游迁移注意事项

前五项行为由 iOS 的 Scripts/vendor_rime.py 注入，后两处性能优化直接维护在引擎。旧脚本会删除并重建导入目录，**不要在已有分叉上直接运行**。需要比较上游新版本时，在隔离目录生成参考树，保留本地独立实现。未来重写后更新本表，记录新入口、替代的行为和测试，避免复活已删除的逻辑。

- 九键简拼预览通过 context.h 的 Preview 与 composition.h 的 Swap 暂存主菜单。上游若新增输入、光标或分段状态，核对交换和恢复范围。Bridge.cc 的 vime_rime_preview_initials 不应消费待上屏文本。复跑 T9Tests 的菜单、光标和提交测试。
- C 桥和光标位于 [Bridge.cc](../../Dependencies/VimeRime/Sources/CRime/Bridge.cc) 与 include/VimeRime.h。会话、纠错、个性化和模型排序见 [Chinese](../../Sources/VimeCore/Chinese)。分段选词、音节锁定和中间编辑需走宿主回放。
- 方案在 [Schema](../../Dependencies/VimeRime/Schema)。词典、OpenCC、Boost 等有独立来源，不随 librime 游标自动更新。格式变化需验证现有资源、全新安装和已有用户词库副本；必要时同步 iOS 构建脚本与 Android 资源包。
- 测试入口为 [CRimeTests](../../Dependencies/VimeRime/Tests/CRimeTests)、中文会话测试和 [查词与组句报告](../Research/Decoding.md#复核)。对优化记录开关模型的首批就绪、首选、有序前五、上屏及学习结果。

### 备份与单次学习

Bridge.cc 的内部备份在普通三列之外用 vime-learned 标记有学习时间的记录。恢复仍按 UserDbImporter 合并次数，保留本地已有时间，仅在缺少时间时补最小正值，避免 MarkImported 将仅学习一次的词当成未使用过的导入词。普通文本导出仍为三列，普通导入不接受来源标记。旧备份无法区别两类单次记录，沿用原有处理。该格式不重建动态词频或原始时间。

上游修改 TableDb、UserDbImporter 或 MarkImported 时，复跑 ChineseLearnedProvenanceTests 并单独启动 RimeImportedWordTests。核对普通导入、单次学习、重复恢复及更高的本地次数。

待合并用户词使用 dict/tsv 的 TsvReader::read_complete() 区分空文件和未读完的文件。迁移时保留读取失败后的重试和队列顺序，覆盖不可读文件、空文件和后续删除。
