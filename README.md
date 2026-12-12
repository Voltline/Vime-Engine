# Vime-Engine

[Vime iOS](https://github.com/Voltline/Vime) 和 [Vime Android](https://github.com/Voltline/Vime-Android) 的共享输入引擎，使用 Swift Package Manager 构建。

- `VimeCore` 处理中文、日文、韩文和英文输入，包括组词、候选排序和用户词库学习。
- `VimeDictionary` 提供 azooKey 默认词典，供 iOS 键盘扩展使用。

键盘界面、系统交互、模型和预编译词库由客户端提供。开发使用 `dev` 分支，稳定版本使用 `main` 分支。

## 测试

在 macOS 15 或更高版本上安装 Swift 6.4 工具链，在仓库根目录运行以下命令。

```sh
swift test
```

如需运行 Rime 集成测试，请把路径替换为本地预编译词库的位置。

```sh
VIME_RIME_DATA=/path/to/RimeData.bundle swift test --package-path Dependencies/VimeRime
```

## 许可

采用 [GPL-3.0 或更高版本](LICENSE)，附有[额外许可](LICENSE-EXCEPTION)。第三方组件保留各自的许可声明。
