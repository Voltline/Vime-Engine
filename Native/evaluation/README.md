# 逐键对照

`cases.json` 包含人工设计的输入和可接受结果。`reference.json` 记录旧引擎对每条命令的预编辑、前五、上屏和首音节选项。分数按人工答案计算。旧版排名用于定位变化，新增的正确候选也能得分。

## 复现

在仓库根目录执行。生成旧版参考需要 macOS、Swift 工具链、含旧提交的 Git 历史及配套的 iOS 资源。比较现有结果只需要 Python 3。

```sh
ev=Native/evaluation
bash "$ev/capture.sh" ../Vime/Shared/Resources /tmp/legacy.json
python3 "$ev/compare.py" --capture /tmp/legacy.json --strict
python3 "$ev/compare.py" --native .build/native/vime-replay .build/native/demo.vdict --save /tmp/native.json
```

`capture.sh` 从固定提交导出临时包，增加取样入口，挂载宿主的资源目录。指定空目录 `VIME_PROBE_DIR` 可复用构建缓存。`--strict` 适用于同配置复测，任何一步出现差异都返回非零。跨引擎对比时看各布局分组的首选、前五、前五截断倒数排名均值及首个分歧。编辑类用例单独检查。无法执行的用例保留在分母中并计入 `missing`。日期类候选归一化为日期占位符，保留它们在列表中的位置。

## 基线来源

- 旧版为 Vime-Engine `0a20e47`，使用该提交的 `Package.resolved`、macOS SwiftPM Debug 构建。iOS 资源来自 Vime `c288d77` 的 `Shared/Resources`，Git 树 `88c424f0f52bf7808523fd5151954191e0aba5ed`。两次采集共用配置，48 组、每轮 289 个事件，逐步输出相同。
- 每组从新会话开始。关闭学习、神经排序、实时转换和联想，左侧上下文为空。日语同步查询，中文等待当前候选返回。这里测量文档编辑指令与首次就绪的候选，实际宿主渲染及模型耗时需在客户端测量。
- `platforms.json` 另存历史的两端候选样例。iOS 参考来自 Vime-Android `789de36` 的 `docs/ios-candidates.txt`，输入源为 iOS `a47e1fa`。Android 来自拆分试验在 arm64 模拟器上的仪器测试，按相同键串、模型开关和日期占位符对比，20 组前五顺序一致。该批使用异步候选与实时转换，和逐键基线分开统计。
- 设备验收仍需记录真机型号、系统、构建类型、资源版本、冷热启动与内存压力分组，比较同一台设备的旧版与新版。模拟器与桌面数据不能用于判定这些性能门槛。
