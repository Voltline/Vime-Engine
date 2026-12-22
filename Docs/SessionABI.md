# 会话接口 v1

[文档首页](README.md) · [宿主接入](Integration.md) · [输入流程](Architecture.md) · [English](en/SessionABI.md)

一次操作按 `send → read → ack` 处理。只有携带非零回执的编辑需要确认。文本长度按 UTF-8 字节计算，预编辑光标按 UTF-16 码元计算。

SwiftPM 引用 `VimeABI` 产品，C 或 C++ 代码包含 [VimeABI.h](../Sources/CVimeABI/include/VimeABI.h)。运行时仍需 Swift、Rime、azooKey 和对应资源。这个接口与 `feat/native-engine` 里的独立 C++ 实验分开维护。

## 输入一次按键

1. 在能处理主队列任务的主线程检查 `vime_v1_version() == 1`，按语言调用 `vime_v1_open`。返回零表示初始化失败。中文需要宿主先放好 RimeData.bundle，日语转换需要默认词典。
2. 用 `vime_v1_send` 发送操作。文字传 UTF-8 字节数，移动光标传预编辑文本中的 UTF-16 偏移。光标和文本分开返回。移动后，转换器可能重新划分音节。
3. 调用 `vime_v1_read`。回调依次给出编辑指令、预编辑文本及选区、候选栏。回调里的字符串只在本次回调内有效，按长度复制。收集完一帧再操作输入框，回调内不能向同一会话发命令。
4. 如果帧带有非零 `receipt`，只执行一次这批指令。调用 `vime_v1_ack`，成功传 1，输入框已切换或写入失败传 0。失败时引擎清空待写入的编辑并重置会话。确认后再读一帧，直到没有待处理的指令。未确认时读取会返回同一批指令，发送新按键会返回 `VIME1_BUSY`。
5. 主队列会异步更新候选和提交结果。宿主可在刷新时检查 `vime_v1_revision`，变化后重新读取。用户点选时把同一帧的索引和版本传给 `VIME1_SELECT`。遇到 `VIME1_STALE` 时刷新候选，丢弃这次点击。
6. 用完调用 `vime_v1_close`。句柄只在本进程有效。

## 当前范围

独立会话只暴露候选栏前 60 项。Android 宿主接口还支持布局切换、展开翻页、上下文同步、个性化策略、隐私模式和异步通知。新开的 C 会话独立持有输入状态，不能和现有键盘同时处理同一串按键。

[最小 C 客户端](../Tests/CABIProbe/probe.c) 由 `swift test` 编译和执行。带真实中文词典验证时，从引擎仓库运行以下命令。测试使用临时用户目录。

```sh
VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle" swift test
```

## Android 宿主

JNI 检查版本后调用一次 `vime_v1_host_start`，注册主线程更新回调。按键和宿主控制通过 `vime_v1_host_send` 发送。常用操作复用 v1 命令编号，设置、词库等扩展使用 `VIME1_CONTROL`。语言编号沿用 Android 的 0、1、2，和独立会话的 `VIME1_ZH` 等常量分开。

用户文本和 JSON 结果均按 UTF-16 单元数传递，JNI 在回调期间复制为 Java 字符串。同步回调的上下文仅在本次调用有效，后台候选和延迟上屏使用启动时注册的回调。宿主沿用自己的编辑确认逻辑，无需再调用独立会话的 `ack`。字段定义见[接入指南](Integration.md)。
