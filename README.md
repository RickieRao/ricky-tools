# Screenshot · Mac 截图工具

按 `⌃⌘A` 冻结屏幕，拖出选区，按回车复制，再用 `⌘V` 粘贴。支持多屏框选、取色、标注、遮挡和保存 PNG。截图在本机处理，无第三方依赖。

## 从源码运行

- **运行**需要 macOS 14 或更高版本。
- **构建**需要 Swift 6.2 或更高版本，可使用 Xcode 或 [Apple Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)。尚未安装时执行 `xcode-select --install`，安装后用 `xcrun swift --version` 检查版本。

从 GitHub 克隆仓库，或选择 **Code → Download ZIP** 并解压。在终端进入包含 `Makefile` 的项目根目录，执行以下两条命令。

```sh
make release
open release/Screenshot.app
```

首次构建会自动创建 `release/`。以后可以直接在 Finder 中双击 **release/Screenshot.app**，无需重新编译，也无需复制到「应用程序」。

启动后，屏幕顶部的菜单栏会出现取景框图标。应用没有主窗口或 Dock 图标。首次截图时按提示允许屏幕录制。若系统要求重启，请从菜单栏退出「截图」，再打开同一个应用包。

## 常用操作

| 操作 | 效果 |
| --- | --- |
| `⌃⌘A` 或菜单栏「截图」 | 冻结屏幕。快捷键冲突时可在「设置…」中改键 |
| 框选前按 `⌘C` | 复制放大镜显示的 sRGB 色值并退出 |
| 拖出选区 | 在一块屏幕内框选，拖动手柄调整大小。未选工具时可拖动选区内部平移 |
| 点击标注工具 | 使用矩形、椭圆、箭头、画笔、马赛克或文字。再次点击当前工具收起样式面板 |
| 输入文字 | `⇧Enter` 换行，回车或点击虚线框外提交。输入法选字优先 |
| `⌘Z` | 编辑文字时撤销本段输入，其他时候撤销上一笔标注 |
| 回车、`⌘C` 或绿色对勾 | 复制带标注的选区。编辑文字时 `⌘C` 只复制所选文本 |
| `⌘S` 或下载图标 | 保存 PNG，保留剪贴板内容 |
| `Esc` | 取消当前操作或退出截图 |

遮盖敏感内容时，选择「马赛克 → 实心遮挡」并检查覆盖范围。普通马赛克仍保留局部平均色。

## 本地开发

改完代码后，先从菜单栏退出旧实例，再运行 `make run`。调试版和优化版可并排存放，建议一次只运行一个，避免抢占全局快捷键。

| 命令 | 用途 |
| --- | --- |
| `make run` | 构建并打开调试版 `release/Screenshot-Debug.app` |
| `make build` | 只构建调试版 |
| `open release/Screenshot-Debug.app` | 直接打开已有调试版 |
| `make debug` | 用 LLDB 加载调试版，输入 `run` 启动 |
| `make test` | 运行 Swift Testing 测试 |
| `make release` | 构建优化版 `release/Screenshot.app` |
| `make clean` | 退出应用后执行，清理 SwiftPM 构建产物和两个应用包 |

`release/` 存放本机应用包，`.build/` 存放 SwiftPM 中间产物。两者均由 [`.gitignore`](.gitignore) 忽略，无需手动创建或提交。新电脑下载源码后重新构建即可。

两个版本使用不同的应用标识，默认采用本机临时签名，未经公证。切换版本或重新构建后，macOS 可能要求再次授权。如果录屏开关已开启但仍提示无权限，先退出应用，在「系统设置 → 隐私与安全性 → 录屏与系统录音」中移除该版本的旧条目，再打开刚构建的应用并发起截图。

## 首次推送到 GitHub

如果本地 `main` 已有提交且尚未配置远程仓库，在 GitHub [新建空仓库](https://github.com/new)，跳过 README、.gitignore 和许可证初始化。将下方的 `你的用户名` 换成实际账号，仓库名以 `screenshot` 为例。

```sh
git remote add origin https://github.com/你的用户名/screenshot.git
git push -u origin main
```

使用 `git clone` 下载的项目已有 `origin`，无需重复添加。可用 `git remote -v` 核对推送地址。详见 [GitHub 的本地仓库导入说明](https://docs.github.com/zh/migrations/importing-source-code/using-the-command-line-to-import-source-code/adding-locally-hosted-code-to-github)。
