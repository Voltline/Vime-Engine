# Vime Engine 文档

引擎将按键和上下文转换为预编辑、候选和编辑指令。中文由 Rime 查词和组句，日语由 azooKey 转换。VimeCore 负责会话状态、排序、个性化和交付。宿主负责键盘、系统输入框和资源部署。

## 接入与调试

| 要解决的问题 | 入口 |
|---|---|
| 两端如何锁定版本、部署资源、运行首个会话 | [接入指南](Integration.md) |
| 一次按键经过哪些模块，为什么预编辑还在但候选已变 | [输入流程](Architecture.md) |
| C 或 C++ 怎样发命令、读取快照、确认写入 | [会话接口 v1](SessionABI.md) |
| 两端同一串按键结果不同 | [排查顺序](Integration.md#同一串按键在两端结果不同) |

## 研究与决策

[研究报告总览](Research/README.md)按问题汇总结果与反例。先看[测量方法](Research/Methods.md)辨别计时范围，再进入单项报告。最近的独立实验是[候选生成与快照复用](Research/CandidateReuse.md)。

## 维护与历史

- 升级依赖从[上游维护流程](Upstream/Maintenance.md)开始。按组件查阅 [Rime](Upstream/Rime.md) 和 [azooKey](Upstream/AzooKey.md) 的差异地图及[首次审计](Upstream/Reviews/2026-12-17-baseline.md)。
- 来源、许可和构建适配见 [VimeRime](../Dependencies/VimeRime/UPSTREAM.md)、[VimeSentencePiece](../Dependencies/VimeSentencePiece/UPSTREAM.md) 和 [AndroidShims](../AndroidSupport/Sources/AndroidShims/README.md)。
- [共享引擎迁移记录](SharedEngine.md)保留 M0 至 M7 的基线与验收。[全自研方案](History/Rewrite.md)已暂停，文中的阶段编号独立于共享引擎。
