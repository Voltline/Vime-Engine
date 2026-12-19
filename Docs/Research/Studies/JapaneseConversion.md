# 日语整句候选在哪里丢失

[研究索引](../README.md) · 2026-12-19 · Vime-Engine 4138218 · azooKey 2ded571

## 结论

优先验证 P0.2。20 条同音搭配中，默认转换首选命中 12 条，前五 16 条。4 条未出现在普通候选池的目标，在 azooKey 完整匹配结果中都存在。[第二轮回放](JapaneseCandidateStudy.md) 已验证复用同一次解码的整句，并对照模型、学习、预测和耗时。默认候选、学习规则和纠错阈值保持不变。

## P0.2 搭配与整句输出

macOS Swift Debug，关闭 VimeML、学习和额外键位纠错，无左文。按假名一次输入，逐例重置，严格匹配预设表记。样本有意集中在歧义词，其他写法也可能合理。数据仅衡量指定目标的可达性。

| 层次 | 首选 | 前五 | 目标出现 |
|---|---:|---:|---:|
| Vime 基础排序，N_best 分别为 10、30、60 | 12 | 16 | 16 |
| azooKey 普通输出，autoMix，N_best 10 | 11 | 16 | 16 |
| azooKey 普通输出，关闭日语预测，N_best 10 | 12 | 17 | 17 |
| azooKey 完整匹配，N_best 10 | 12 | 17 | 20 |

后面三行直接调用转换器，不带 Vime 动态词表和重排。完整匹配使用上游 CLI 同款包内选项 requestQuery = .完全一致，只作诊断。对照 [转换器实现](https://github.com/azooKey/AzooKeyKanaKanjiConverter/blob/2ded571b756c65467a36cd9e02d06f2d828047fc/Sources/KanaKanjiConverterModule/ConverterAPI/KanaKanjiConverter.swift#L1014-L1109)，普通模式先取最多五个整句，再与预测等竞争五个位置，后面还会补文节和单词。最终列表很长也可能缺整句。Vime 展开前缀后，20 条的目标排名不变。

| 目标 | 完整匹配名次 | 关闭预测后普通输出 |
|---|---:|---|
| 紙を折る | 17 | 未出现 |
| 飴をなめる | 6 | 未出现 |
| 風邪をひく | 7 | 未出现 |
| パンを焼く | 5 | 第 5 |

前 3 条的目标也能由分段前五拼出，但枚举组合会放大歧义。第 4 条受混排影响。另有厚い本、髪を切る、箸を使う、服を着る已在前五，可单独测试重排。参考 [Mozc 的搭配处理](https://github.com/google/mozc/blob/ab464869f9730206a0d79a38490f25a7bc4d727f/src/rewriter/collocation_rewriter.cc)，它检查相邻文节、排除项和相对代价差。Vime 没有相同的代价尺度，不能照搬其 3453 阈值。

第一轮提出的验证方案是在离线实验中保留未混排的前 20 条整句作为对照池，沿用原读音、切分和消费范围。比较原池、只扩池、扩池加评分。加入未参与设计的样本和反例，同时测模型开关、正确首选保留、逐键跳动、P95 和峰值内存。若只能提升候选覆盖而无法改善实际前五，或引入稳定首选退化，暂停接入。避免每键再请求一次完整匹配。

## P0.1 手动切分

[Mozc](https://github.com/google/mozc/blob/ab464869f9730206a0d79a38490f25a7bc4d727f/src/rewriter/user_boundary_history_rewriter.cc) 在允许学习的转换中记录手动变更，最多组合五个文节，已手动调整的当前请求不再套用历史。Vime 的 firstClausePrefixCandidates 补查最长首段，另有偏好记忆和 azooKey 学习。

隔离 6 个临时学习目录，分别在「きょうはいしゃにいく」选今日、今日は，在「ここではきものをぬぐ」选ここで、ここでは，在「にわにはにわとりがいる」选庭には、庭。用 conversionLength 指定假名长度，调用 complete 后重置并重新查询整串。普通列表中目标初始第 7 至 18 位，第三次选择后均排第 2。这里测的是可选前缀排名，不能推出引擎已经记住整句的切分方式。先保留现有学习，后续用相同前缀接不同后文测试错误迁移。

## P1.1 手机预测与纠错

[Mozc](https://github.com/google/mozc/blob/ab464869f9730206a0d79a38490f25a7bc4d727f/src/prediction/dictionary_predictor.cc) 依赖输入方式、候选数量和纠错最短长度。Vime 的 CandidatePredictionPolicy 已对单词与多词做不同限制。按 KeyboardSession.refresh 规则将待定词尾 n 在查询副本中转换为ん。两个独立引擎分别开关额外纠错，20 个正常罗马字词共 119 帧，首选差异 0。关闭额外纠错时 30 帧预测居首，均含未转换的 ASCII，63 帧纯假名中为 0。未测错键召回或异步发布，不调整阈值。

## P1.2 词对学习

[Akaza](https://github.com/akaza-im/akaza/blob/afb4a3336ff3c1698a42c2452292b9f0310edaf9/libakaza/src/graph/lattice_graph.rs#L162-L182) 在路径边上优先取个人词对代价，再回退到系统词对或未知代价。azooKey 的 LearningMemory 已学习文节对，Vime 还使用左文连接分和偏好记录。

取厚い本、髪を切る、紙を折る、箸を使う、飴をなめる、風邪をひく、熱いお茶、暑い夏，各自在新目录里分前 3 个假名和剩余部分，依次显式确认两段。重置后重新输入，首选从 2/8 到 8/8。样本依据首轮表现挑选，限同一进程内立即重输，未验证重启持久性、跨句泛化或宿主回执。暂缓引入另一套词对模型。

## 复测输入

- 搭配按下表顺序输入。每个宽度新建引擎，读取 candidates、currentPool 和 addingPrefixCandidates。直接调用转换器时分别使用 autoMix、disabled，按普通和完整匹配各跑一遍。
- 罗马字逐键输入 tenki、ashita、arigatou、densha、gakkou、shashin、sushi、sakura、konnichiha、kaban、tamago、jitensha、hon、kaeru、oyasumi、kasa、bentou、kippu、ryokou、chizu。

| 读音 | 目标 | Vime 基础排名 | 完整匹配排名 |
|---|---|---:|---:|
| あついほん | 厚い本 | 3 | 3 |
| あついおちゃ | 熱いお茶 | 1 | 1 |
| あついなつ | 暑い夏 | 1 | 1 |
| かみをきる | 髪を切る | 2 | 2 |
| かみをおる | 紙を折る | 未出现 | 17 |
| はしをわたる | 橋を渡る | 1 | 1 |
| はしをつかう | 箸を使う | 2 | 2 |
| ふくをきる | 服を着る | 2 | 2 |
| しゃしんをとる | 写真を撮る | 1 | 1 |
| せきをとる | 席を取る | 1 | 1 |
| あめがふる | 雨が降る | 1 | 1 |
| あめをなめる | 飴をなめる | 未出现 | 6 |
| じしょをひく | 辞書を引く | 1 | 1 |
| かぜをひく | 風邪をひく | 未出现 | 7 |
| みずをのむ | 水を飲む | 1 | 1 |
| ほんをよむ | 本を読む | 1 | 1 |
| でんしゃにのる | 電車に乗る | 1 | 1 |
| はなをかざる | 花を飾る | 1 | 1 |
| くつをはく | 靴を履く | 1 | 1 |
| ぱんをやく | パンを焼く | 未出现 | 5 |
