# 中文输入研究收尾

[前一轮](ChineseAdmission.md) · [实验工具](../../../Tools/SearchStudy) · [上游筛选](RimeTriage.md)

本轮以 b44c555 的中文行为为基线。保留用户词载入优化和整批纠错评分跳过。其他方案只留在实验工具。所有输入为合成回放，用户库在独立临时目录新建。Mac 上的耗时只用于比较本机版本。

## 第五位留给谁

[616 条输入](../../../Tools/SearchStudy/reference/segments.txt)中跳过 12 条、27 条未到达该环节。577 条中原有 382 条目标在前五，218 条有目标前两字的分段候选。用目标前两字衡量可见性，无法据此推断用户一定会先选两个字。

| 第五位允许补句的条件 | 插入 | 新增整句命中 | 移出目标前两字 | 移出任意目标前缀 |
|---|---:|---:|---:|---:|
| 非完整拼写，至少两个分段候选，第五位空缺或为分段 |122|9|12|16|
| 加限定，仅替换单字或填空 |2|0|0|1|
| 加限定，仅在原列表已有变化时替换 |44|3|3|5|
| 两个限定同时成立 |0|0|0|0|

四组均未移出目标整句。新增命中不足以抵消分段入口损失，维持原布局。

## 生成与纠错先后到达

[748 条配对](../../../Tools/SearchStudy/reference/support.txt)中有 32 条纠错单独运行会领先，14 条同时有生成首选。沿用原有 4.0 分差做额外实验，要求原文能按简拼读通、纠正后少一字，并向 Rime 查询去掉重复键的拼写。仅允许 Rime 无纠错整串首选佐证时，额外移动 7 次，其中命中 6 次、仍未命中 1 次。放宽到前三或前八均为 7 次命中、2 次未命中。新增命中全部来自同一个探索组。额外查询还会引入第二次换首选的机会，保留当前置信门槛。

## 用户词与学习

[四轮交替进程测试](../../../Tools/SearchStudy/reference/userdb.txt)取中位数。每轮先在单独进程导入，再从启动 Rime 计到首个 60 项快照，包含建会话和选择方案。文件缓存可能已热。热查询计同输入第二次设置至快照完成。峰值为进程 RSS。

| 用户词与首音节分布 | 首屏 ms，前 → 后 | 峰值 MiB，前 → 后 | 热查询 p95 μs，前 → 后 |
|---|---:|---:|---:|
|500 分散|27.64 → 26.65|16.70 → 16.66|195.60 → 191.02|
|500 集中|26.31 → 28.44|16.64 → 16.59|178.44 → 174.35|
|1 万分散|39.94 → 33.03|19.96 → 19.91|195.77 → 188.08|
|1 万集中|41.63 → 36.76|19.88 → 19.79|171.40 → 168.00|
|3 万分散|55.36 → 40.26|24.37 → 24.30|195.60 → 190.94|
|3 万集中|56.77 → 41.23|24.19 → 24.12|172.19 → 170.85|

收益集中在大库载入。LevelDB 游标复用字符串，字段扫描保留原数值转换，缓存先检查已有顺序，乱序仍排序。待写入更新复用现成键。保留原事务边界和学习公式。未测分配次数。小库和热查询无一致提速，空库全拼与九键 p95 分别由 348.40、435.12 变为 363.44、446.92 μs。空库 1308 个快照和有库 576 个快照的首选与菜单差异中位数均为零。

[学习专项](../../../Tools/SearchStudy/Learning.cpp)覆盖异常数值、两会话共享写入、跨会话撤销、提交、撤销删除、重开核对计数和一万条导入导出逐行比对。未模拟断电和写盘失败。

## Rime 内部结构

[隔离原型](../../../Tools/SearchStudy/reference/layouts.txt)比较 606 个全拼前缀、382 个九键前缀、320 条完整输入。堆排序使 213 个菜单变化，其中 6 个首项变化。连续有序数组替换音节图内层映射后菜单一致，三组热查询累计耗时分别从 70.77、51.95、48.03 降至 69.66、50.94、46.89 ms。小幅差异不足以支持增加自定义容器维护成本。两种实现仅用于验证上游思路。

## 模型预算

360 条输入中 354 条进入比较。计数为模型前缀和评分 token 之和。先运行基准再运行变体，时间受缓存和并发影响，不把时间差当作确定收益。

- [关闭前缀复用](../../../Tools/SearchStudy/reference/prefix.txt)从 168781 增至 169126，3 条决策的分数不同，候选与是否领先一致。保留现有复用。
- [逐项过滤](../../../Tools/SearchStudy/reference/budget.txt)缩小 13 批，减少 1744 个 token。改变批形状可能影响浮点结果。
- [整批跳过](../../../Tools/SearchStudy/reference/batch.txt)省下 6 批、539 个候选和 1536 个 token（0.91%）。两组过滤均未改变决策及其得分。选用整批方案，保留有竞争力批次的顺序与形状。

候选的对数概率之和至多为零。按原减法顺序，若所有候选在零分时仍无法严格超过展示门槛，就省去整批模型调用。缺少原文分数时仍照常评分。查词、去重和展示阈值保持原样。

## 会话与回归

[逐键回放](../../../Tools/SearchStudy/reference/closure-session.txt)和[独立复跑](../../../Tools/SearchStudy/reference/repeat-session.txt)各 87 组。相对上一轮简拼保护版，最终首选命中 24 → 23，前五 37 → 37，纠错首选 4 → 4，首轮正确后改错均为 0，观察到首选变化 33 → 32。首次结束时仍有 1 条生成未完成，复跑为 0。原输入全部保留。

唯一丢失的首选在 normalSlip 组最后一条，首轮已经不同，仍在前五。取 trust 的第 16 至 20 条，按旧、新、新、旧交替运行，两版各两次均为前五命中、首选未命中。短序列未复现版本差异，完整序列中的差异原因未确定。不能据此认定准确率提高或完全无损。

VimeCore 所在包 51 项通过。VimeRime Release 41 项通过，跳过 2 项手动导出和 1 项计时测试。未测试移动设备。

## 复测

沿用[送评实验](ChineseAdmission.md)的工作目录、资源、Debug 对象和独立 overlay。先在引擎根目录运行 swift test，再进入 Tools/SearchStudy。以下 W 是引擎绝对路径，resources 指向 iOS Shared/Resources，out 是含有 pkg 的临时目录。

```bash
set -eo pipefail
for mode in segments joint batch budget prefix; do
  bash replay.sh "$W" "$resources" "$out" "$mode" > "$out/$mode.rows"
  if [ "$mode" = joint ]; then
    python3 -B joint.py < "$out/$mode.rows"
  else
    python3 -B compare.py "$mode" < "$out/$mode.rows"
  fi
done
bash score.sh "$W" "$resources" "$out" Session > "$out/after.session"
python3 -B sessions.py "$out/before.session" "$out/after.session"
bash variant.sh "$W/Dependencies/VimeRime" "$out/db-fast"
bash learning.sh "$W/Dependencies/VimeRime" "$out"
python3 -B measure.py "$resources/RimeData.bundle" "$out/vanilla" "$out/db-fast"
python3 -B check_replay.py
```

before.session 与 vanilla 在改前工作树用 score.sh 和 variant.sh 生成。布局实验在改前树调用 overlay.py 分别准备三份副本。对后两份分别运行 variants.py 副本路径 heap 和 variants.py 副本路径 flat，再用 variant.sh 分别编译三份副本，按 probe、heap、flat 的顺序传给 measure.py。不要在同一个副本上叠加两种布局。
