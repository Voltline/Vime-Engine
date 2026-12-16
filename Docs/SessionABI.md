# 会话接口 v1

SwiftPM 引用 `VimeABI` 产品，C 或 C++ 代码包含 [VimeABI.h](../Sources/CVimeABI/include/VimeABI.h)。运行时仍需 Swift、Rime、azooKey 和对应资源。这个接口与 `feat/native-engine` 里的独立 C++ 实验分开维护。

## 输入一次按键

1. 在能处理主队列任务的主线程检查 `vime_v1_version() == 1`，按语言调用 `vime_v1_open`。返回零表示初始化失败。中文需要宿主先放好 RimeData.bundle，日语转换需要默认词典。
2. 用 `vime_v1_send` 发送操作。文字传 UTF-8 字节数，移动光标传预编辑文本中的 UTF-16 偏移。光标和文本分开返回。移动后，转换器可能重新划分音节。
3. 调用 `vime_v1_read`。回调依次给出编辑指令、预编辑文本及选区、候选栏。回调里的字符串只在本次回调内有效，按长度复制。收集完一帧再操作输入框，回调内不能向同一会话发命令。
4. 如果帧带有非零 `receipt`，只执行一次这批指令。调用 `vime_v1_ack`，成功传 1，输入框已切换或写入失败传 0。失败时引擎清空待写入的编辑并重置会话。确认后再读一帧，直到没有待处理的指令。未确认时读取会返回同一批指令，发送新按键会返回 `VIME1_BUSY`。
5. 主队列会异步更新候选和提交结果。宿主可在刷新时检查 `vime_v1_revision`，变化后重新读取。用户点选时把同一帧的索引和版本传给 `VIME1_SELECT`。遇到 `VIME1_STALE` 时刷新候选，丢弃这次点击。
6. 用完调用 `vime_v1_close`。句柄只在本进程有效。

## 当前范围

v1 只暴露候选栏前 60 项。布局切换、展开翻页、上下文同步、个性化策略、隐私模式和异步通知仍由客户端已有宿主处理。新开的 C 会话独立持有输入状态，不能和现有键盘同时处理同一串按键。

[最小 C 客户端](../Tests/CABIProbe/probe.c) 由 `swift test` 编译和执行。带真实中文词典验证时，从引擎仓库运行以下命令。测试使用临时用户目录。

```sh
VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle" swift test
```
