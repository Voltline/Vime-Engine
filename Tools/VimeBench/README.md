# Vime-Bench · M9

用 Apple Silicon Mac 上的 Release VimeCore 回放中文输入，记录逐键候选，再用相同的观测比较交互策略。[实验约定](Protocol.md) · [首轮报告](../../Docs/Research/M9Benchmark.md)

## 运行

从仓库根目录执行。需要 Swift 6.4 的 Xcode SwiftPM 构建布局、Python 3.10 以上，以及带 RimeData.bundle、中文 VimeML 与过滤表的本地 iOS 资源。资源不随引擎分发。

```bash
export VIME_RESOURCES="$HOME/Documents/Sources/Vime/Shared/Resources"
out="$(mktemp -d)/run"
bash Tools/VimeBench/run.sh "$out"
```

默认串行。BENCH_JOBS 可指定六组主实验的并发进程数。性能评估保持串行，记录设备、系统版本、资源和调度。输出目录须不存在。仅回放仓库中的合成输入，使用全新临时 Rime 目录、独立偏好和内存搭配缓存。每个进程一份状态。候选只记单次输入内的编号，0 是目标，其余编号没有跨用例含义。仅对可信本地数据运行，勿将原始输入或私有资源加入仓库。

构建脚本生成临时源码副本，修改测试用候选数量、位置代价和缓存路径。源码定位点不符会中止。所有实验保留线上排序、生成和纠错窗口。V0 关闭中文模型，仍使用引擎原有查词、纠错和显示路径。V2 在测试前固定写入历史。主实验用 60 个目标，两个前文和六种打法，每组应有 720 条。长句补测 18 个目标，每组 216 条。格式见 cases.txt，拼音逐字分隔，最后两列为前文。不要将模型训练材料当成未见样本。

## 分项复查

- build.sh 创建新输出目录并编译。measure.sh 执行六组主实验。cache.sh 复核换题、撤销和反馈。checks.sh 复跑基线、长窗口和连打短句。confirm.sh 独立复测简拼。参数均为同一绝对输出路径。
- traces 内是各变体逐键记录和 macOS time -l 进程指标。checks 存放重复及加长观察结果，initials 是简拼复核。revision 记录源码基底、工具链和资源指纹。输出包含候选定位所需的数字，不存储生成文本。
- 分析只需标准库。可在不重新调用引擎的情况下用以下命令重建表格。

```bash
python3 -B Tools/VimeBench/test_bench.py
python3 -B Tools/VimeBench/analyze.py "$out/traces"
python3 -B Tools/VimeBench/checks.py "$out"
python3 -B Tools/VimeBench/confirm.py "$out"
```

## 读数

| 输出 | 口径 |
|---|---|
| analysis/engine.csv | 每条输入的前一、前五、前二十命中，首帧命中、同键首选和前五变化次数、末键首个可用列表毫秒数。wins、losses 是首选相对 V1 的逐题得失，long 对同轮 cut150。缺帧不算命中，时延分位数只对有帧样本计算。 |
| analysis/paired.csv | 按目标词整组重采样 5000 次，两个前文、六种打法与三次策略重复共用一个权重。命中差单位为比例，成本差为模拟秒/字。未作多重检验校正。 |
| analysis/policies.csv | 七种行为参数下的操作数、误上屏、漏察觉、重试、仍未解决、完成率、每字操作和模拟成本。KSPC 为逐条操作/字的均值，KySS 为总目标字数除以总选词动作。 |
| analysis/stability.csv | 同题重复的命中状态差异，以及同一 450 ms 轨迹中从 150 ms 至末帧的候选身份变化。两次独立回放不比较匿名编号。 |
| analysis/initials.csv | 四轮互换执行顺序的简拼复核，第 3、4 轮倒序。样本为原词集，检验可重复性，不估计陌生词泛化。 |
| analysis/phrases.csv | 连续短句输入，包含相关与通用前文，不拆词。 |
| cache.csv、feedback.csv | 冻结时间的缓存容量与学习反馈诊断。active 指有非零加分。personal_leads 指首选有加分，rescued、displaced 才度量同一菜单中由加分引起的首选得失。 |

每键计时从 type 调用前起。订阅 onCandidatesChange，另在返回及观察期末采样，限 candidatesAreCurrent 的前 20 个文本。pending 同时包含仍在生成的情况。首次可用是会话层观测，不能推断 UI 绘制、点击时刻或最终上屏。长窗口的 cut150 使用同轮轨迹切片，不推断当时的内部 pending 状态。

## 模拟范围

policy.py 将按键、浏览、选择、翻页、删除及一次全拼重试按原研究的假设计价。用户参数都与六种打法交叉，phrase 禁止中途选词。各条件共享伪随机抽样。瞥视代价取 0.25 秒，另测 0.045 和 0.45 秒。逐项检视 0.1 秒，键或空格 0.2 秒，点击 0.35 秒，翻页 0.45 秒，退格 0.17 秒，察觉错误延迟 0.6 秒，早看时的列表变化 0.25 秒。重试使用同题全拼观测，未命中单独记录。成本不含引擎实测时间，避免把并发计算和打字时间相加。只在完成率和漏察觉相近时比较耗时。模型尚未用真人标定。

top5、top15 人为破坏最终正确首选的 5% 或 15%，drop10 以 10% 概率移除目标，jitter 用位置噪声扰动末帧。均为期望概率。保留原首选长度估计退格成本。只检查同类劣化的方向，不预设跨类别排序。

## M9.1 至 M9.5

在仓库根目录执行。使用全新输出目录。四组主实验默认串行，本报告用 BENCH_JOBS=4，第二次复测始终串行。回放用 V6 同时设置 16 个普通候选和 0.5 位次代价，仅限评测可执行文件。缓存原型仅由 Cache-study --adaptive 启用。

```bash
export VIME_RESOURCES="$HOME/Documents/Sources/Vime/Shared/Resources"
out="$(mktemp -d)/run"
python3 -B -m unittest discover -s Tools/VimeBench
bash Tools/VimeBench/build.sh "$out"
BENCH_JOBS=4 bash Tools/VimeBench/transfer.sh "$out"
bash Tools/VimeBench/followup.sh "$out"
# 仅当本地已有 M9.0 两份外部结果时运行
python3 -B Tools/VimeBench/interaction.py "$HOME/Documents/Vime-M9" "$out"
```

[研究结论](../../Docs/Research/M9Followup.md)。transfer/transfer.csv 和 serial/transfer.csv 记录四组与复测。first_p95_ms 按所有有可见帧的键计，missing_keys 给出无帧键数。admission.csv 和 control.csv 按历史量、日新增、顺序和换题天数给出仍生效的旧、新搭配数。motion.csv 按虚拟设备用户成对记录，expression.csv 每列是口语减正式表达的模型分差。interaction.py 读取 Claude/results/{raw.ndjson.gz,calibrators.json} 与 Gemini/rows_m9.csv，仅输出汇总。不要将外部原始语料、模型或用户数据提交到仓库。

### 在线简拼门控复核

```bash
BENCH_JOBS=2 bash Tools/VimeBench/gate.sh "$out"
python3 -B Tools/VimeBench/gate_coverage.py "$HOME/Documents/Vime-M9/Claude/results" "$out/coverage.csv"
```

V7 从当前请求的输入判断是否包含 2 至 4 个拼音声母首字母，跳过 zh、ch、sh 和其他键位布局。每轮请求单独保留决定，延迟排序使用原请求的代价。独立覆盖率脚本只审计原始键串，未重放会话内部状态。输出 gate/transfer.csv、coverage.csv。

### 引擎接入后的复核

V7 使用分支内的排序实现，历史变体由 overlay.py 在编译副本中关闭短简拼分支。回放前按仓库锁定版本检出词典子模块。build.sh 与 followup.sh 使用相同的 SwiftPM 链接对象，排除其他可执行文件与测试目标。

```bash
# 接续上面的 build.sh
BENCH_JOBS=2 bash Tools/VimeBench/gate.sh "$out"
bash Tools/VimeBench/followup.sh "$out"
"$out/Cache-study" Tools/VimeBench/cases.txt --adaptive --compact > "$out/compact.csv"
# 需要外部的 Claude 逐键数据及 Gemini 温度参数
python3 -B Tools/VimeBench/pause.py "$HOME/Documents/Vime-M9" "$out/pause.csv"
```

retention.csv 在 900 个旧搭配后切换 15 天，再回到原话题 3 天。day 0 为换题前，2 和 15 为新话题，16 和 18 为回到旧话题。含耗时的两行分别统计第 1–2、3–15 天写入调用，不含同步落盘时间。restart 以临时目录每天写入后新建缓存实例，模拟内存状态丢失。noise 每天给出互不重复的搭配。compact 只改实验副本的淘汰批量。

pause.csv 读取 Claude/results/raw.ndjson.gz、Claude/syllables.txt 和 Gemini-M94/m94_summary.json。warm 为连续生成末键，cold 为独立冷调用，overlap 和 additional 分别是同组及未参与生成预算对照的实际停顿后列表。后两者没有单独的生成 token 数。置信区间按句簇配对重采样，差值是保留策略减去全量生成。门槛和报告口径见[接入复核](../../Docs/Research/M9Integration.md)。

gate.sh 还会单进程逆序重跑短简拼组，输出 short/transfer.csv。可在不同机器负载下使用新的输出目录重复测量。启动诊断单独运行 `bash Tools/VimeBench/startup.sh "$out"`。每轮交替启动 V1 和 V7，取逆序首个目标的两条提示后再重复一次。startup/startup.csv 中 repeat=0 为第一遍，repeat=1 为同进程复测，rank=0 表示前二十无目标，empty 单列未显示候选。

运行包含词典和模型的完整测试可使用以下命令。

```bash
VIME_RIME_DATA="$VIME_RESOURCES/RimeData.bundle" M4_MODEL_BUNDLE="$VIME_RESOURCES" swift test -c release
```

### M9.5 时间加分与 V7 组合

使用同一份 iOS 资源和新的输出目录，先运行 build.sh，再执行以下两组回放。

```bash
bash Tools/VimeBench/temporal.sh "$out"
BENCH_JOBS=2 bash Tools/VimeBench/gate.sh "$out"
```

temporal.csv 对 9 个完整读音逐键执行 V7 关闭与开启时间加分的配对回放，每次使用固定日期。peak 为节日相关前文，conflict 为同音词前文，empty 为空前文，outside 为节后 30 天。initials、mixed、ninekey 在节日当天复用相关前文，分别检查简拼、混拼和九键。rank 从 1 起，0 表示目标不在候选中。比较完整列表、首选和实际模型调用次数。排序等待放宽到 2 秒以排除机器负载，这组不能用于推断实机延迟。脚本另外在独立进程和临时词库里验证普通选词、空格接受与点选节日首选，依赖 build.sh 构建的内存搭配缓存。gate.sh 继续对照 V1 与 V7 的简拼、混拼、全拼和错拼表现，使用原本的等待窗口。

更新模型时，先以新模型和词典按 testBundledScoresMatchRealDictionaryAndModel 的方式提取九个全拼读音的普通候选及空前文分数，保留四位小数。在独立样本复核相对提升门槛、同音词误改和搭配反馈后再一起更新表格与 manifestDigest。仅替换摘要会让旧分数和新模型混用。

如错拼在 150 ms 附近出现差异，执行 `python3 -B Tools/VimeBench/typo_deadline.py "$out"`。脚本逆序回放 96 条错拼，再按 V1、V7、V7、V1 复测“练习”的两条前文，最后按原顺序延长整组观察至 450 ms。已有完整轨迹时加 `--analyze-only`。输出 temporal-typo.csv 按实际帧时间截断，和 transfer.csv 取循环结束时最后一帧的口径有细微差异。

### M9.3 按键老化

在 macOS 仓库根目录先执行上文的 Release 测试以生成可测试模块。令 MOTOR_DATA 指向 M9.3 简拼原型的 prototype/data 目录，提供 spellings.tsv、latin_abbreviations.tsv 与按字典序排列的 english.txt。语料单独提供。用新的目录运行以下命令。

```bash
bash Tools/VimeBench/TypingIntent/run.sh "$MOTOR_DATA" "$out/typing-intent"
```

输出 summary.csv。existing 为原有语言纠错，off 关闭语言纠错，weight 放行缩写，inside 保护键体内部，after 保护只能按简拼解释的前文。两组使用相同模拟轨迹，noenglish 关闭英文前缀判断。每千键净变化为固定参数方案减对照。仅保存模拟用户的分类计数。
