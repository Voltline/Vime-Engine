# 引擎的由来

[文档首页](README.md) · [接入指南](Integration.md) · [研究报告](Research/README.md) · [English](en/History.md)

Vime iOS 和 Android 原先各有一份转换代码。2026 年 12 月，两端的会话、排序和学习合并为这个 Swift 包。

| 阶段 | 变化 |
|---|---|
| 合并 | 以 iOS 和 Android 的现有实现为基线，补齐两边的差异。中文用 Rime，日语用 azooKey，韩语由 Swift 组字 |
| 统一接口 | 两个键盘走同一套命令，Android 通过 C 接口调用，见[会话接口](SessionABI.md) |
| 独立接入 | iOS 用固定提交的远端 SwiftPM，Android 用加密 AAR，日常构建不需要检出引擎 |
| 性能与排序 | 查词、模型、简拼、个性化等改进，见[研究报告](Research/README.md) |

合并时以两端已有的候选顺序为准，每一步都核对首选和前五。iOS 模拟器上，中文输入的同步调用 P95 由 0.038 ms 变为 0.037 ms，日语按键到候选由 65.6 ms 变为 63.6 ms。

## 为什么没有自研转换器

曾计划替换 Rime 和 azooKey，完全自写查词、组句、词典和学习格式，原型保存在 `feat/native-engine` 分支。真机上它的首批候选更快，例如开启模型的九键 P95 为 8.97 ms，同期共享引擎为 26.72 ms。

项目已暂停。九键的构图只占输入时间约 6%，去掉重复查找已经缩小了一部分差距，而自研还要重做词典、方案、学习迁移，以及简拼、混拼和分段选词的全部行为。它先显示候选再重排，Mac 回放的 60 键长句中有 49 键的前五随后又变化，共享引擎为 0 键。

重新考虑之前，要先证明剩余的延迟无法在现有转换器上解决，并逐项列出替换后的行为差异。完整设计和各阶段的验收记录在 [f130a4f](https://github.com/Voltline/Vime-Engine/tree/f130a4f/Docs)，文件为 `History/Rewrite.md` 和 `SharedEngine.md`。
