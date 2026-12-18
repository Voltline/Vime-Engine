# librime 下游差异

[维护流程](Maintenance.md) · [来源和许可证](../../Dependencies/VimeRime/UPSTREAM.md) · [源码](../../Dependencies/VimeRime/Sources/CRime/vendor/librime/src/rime)

Vime 维护精简后的源码树。允许改写内部结构、拆分模块、改变数据表示。迁移上游修复时，先从输入与预期行为定位对应模块。下表路径相对 librime 的 src/rime。

| 上游位置 | Vime 保留的行为 | 验证重点 |
|---|---|---|
| gear/memory.cc | 学习过滤回调 | 禁学词、隐私会话、普通学习 |
| gear/script_translator.cc、script_translator.h | 纠错排序、整句学习条件。vime_t9 用候选读音显示未上屏输入，不受 spelling_hints 限制。九键在原简拼限制后仅保留能组成完整路径的边，断路回到原图。Apple 和显式启用 VIME_RIME_USE_DISPATCH 的 Swift Android 构建按拼读宽度调度组句系统词查询，独立 NDK 构建保持串行。GetPreeditString 依 DFS 深度保存回溯长度，8 个音节以内用局部数组，超过后按匹配音节数分配 | 混拼、合理原输入、重启后用户词。T9Tests 用 8 和 64 音节配置检查长串输入、退格和选词，其他方案沿用原提示上限。核对系统词典并发只读、用户词串行、每行单写及 Poet 汇合顺序。RimeSmokeTests 覆盖 8、9 音节边界退格、重输和上屏 |
| dict/dictionary.cc | 长词第三音节以后的拼写惩罚、表查找首选顺序 | 长词、简拼、同分次序 |
| dict/table.cc、table.h、dictionary.cc、dictionary.h | b7e129f 减少未命中后的重复查找和复制。M4.12 按较小集合求拼读与词典子节点的交集。M7 只在九键主词典启用二级子节点偏移表，重新加载时失效。搜索状态内联保存三级前缀，命中节点同时用于取词和下探，九键密集拼读索引只在单次查询内存活 | 确认两侧仍按音节 ID 唯一递增，同音、多音、空前缀节点与退格顺序见 T9Tests 和 [M7 回放](../M7NineKey.md)。变更词典映射生命周期时检查偏移表与主表是否仍配对。若调整索引深度，同步复核 Descend、MakeCode 和 TableIndexCode 的容量。Chunk 按终点为短匹配预留容量，长匹配借用与词条同寿命的映射尾码，Peek 时展开。升级时复测长词展开菜单和选词，保持 DictEntry 的独立编码与共享所有权 |
| gear/poet.cc | 74295b6 复用历史并跳过已无机会入选的路径。MakeSentences 每个位置的路径改为连续存储 | 前驱指针依赖起点升序和严格前向边。若改为回写已处理位置，须重新设计引用方式。复测长句切分、同分、退格和排名，见 [M7 收尾](../M7NineKey.md) |

前五项行为由 iOS 的 Scripts/vendor_rime.py 注入，后两处性能优化直接维护在引擎。旧脚本会删除并重建导入目录，**不要在已有分叉上直接运行**。需要比较上游新版本时，在隔离目录生成参考树，保留本地独立实现。未来重写后更新本表，记录新入口、替代的行为和测试，避免复活已删除的逻辑。

- 九键简拼预览通过 context.h 的 Preview 与 composition.h 的 Swap 暂存主菜单。上游若新增输入、光标或分段状态，核对交换和恢复范围。Bridge.cc 的 vime_rime_preview_initials 不应消费待上屏文本。复跑 T9Tests 的菜单、光标和提交测试。
- C 桥和光标位于 [Bridge.cc](../../Dependencies/VimeRime/Sources/CRime/Bridge.cc) 与 include/VimeRime.h。会话、纠错、个性化和模型排序见 [Chinese](../../Sources/VimeCore/Chinese)。分段选词、音节锁定和中间编辑需走宿主回放。
- 方案在 [Schema](../../Dependencies/VimeRime/Schema)。词典、OpenCC、Boost 等有独立来源，不随 librime 游标自动更新。格式变化需验证现有资源、全新安装和已有用户词库副本；必要时同步 iOS 构建脚本与 Android 资源包。
- 测试入口为 [CRimeTests](../../Dependencies/VimeRime/Tests/CRimeTests)、中文会话测试和 [M4 计划](../M4Performance.md)。对优化记录开关模型的首批就绪、首选、有序前五、上屏及学习结果。
