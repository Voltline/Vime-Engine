# Vime Engine 文档

[English](en/README.md)

引擎将按键和上下文转换为预编辑、候选和编辑指令。中文由 Rime 查词和组句，日语由 azooKey 转换。VimeCore 负责会话状态、排序、个性化和交付。宿主负责键盘、系统输入框和资源部署。

英文版在 [en](en/README.md) 目录，文件结构与中文版一致。修改一种语言时同步另一种。

## 接入与调试

| 要解决的问题 | 入口 |
|---|---|
| 两端如何锁定版本、部署资源、运行首个会话 | [接入指南](Integration.md) |
| 一次按键经过哪些模块，为什么预编辑还在但候选已变 | [输入流程](Architecture.md) |
| C 或 C++ 怎样发命令、读取快照、确认写入 | [会话接口 v1](SessionABI.md) |
| 两端同一串按键结果不同 | [排查顺序](Integration.md#同一串按键在两端结果不同) |

## 研究与决策

[研究报告](Research/README.md)按主题各一篇，包含结论、反例和复核命令。阅读数字之前先看[测量方法](Research/Methods.md)。

## 维护与历史

- 升级依赖从[上游维护流程](Upstream/Maintenance.md)开始。按组件查阅 [Rime](Upstream/Rime.md) 和 [azooKey](Upstream/AzooKey.md) 的差异地图及[历次审计](Upstream/Reviews)。
- 来源、许可和构建适配见 [VimeRime](../Dependencies/VimeRime/UPSTREAM.md)、[VimeSentencePiece](../Dependencies/VimeSentencePiece/UPSTREAM.md) 和 [AndroidShims](../AndroidSupport/Sources/AndroidShims/README.md)。
- [引擎的由来](History.md)说明两端怎样合并，以及为什么没有自研转换器。
