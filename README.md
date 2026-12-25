# ricky-tools

个人工具合集。每个工具独占一个一级目录，包含自己的源码、构建脚本、测试和使用说明。

| 工具 | 平台 | 功能 |
| --- | --- | --- |
| [Screenshot](screenshot/README.md) | macOS 14 及以上 | 按 `⌃⌘A` 框选截图，支持取色、标注、遮挡、复制和保存 PNG |

## 运行截图工具

安装 Swift 6.2 或更高版本后，在仓库根目录执行以下命令。

```sh
make -C screenshot release
open screenshot/release/Screenshot.app
```

运行测试可执行 `make -C screenshot test`。首次授权、快捷键和调试方法见 [Screenshot 使用说明](screenshot/README.md)。

## 添加工具

在根目录创建与 `screenshot/` 并列的文件夹，在其中维护工具的 `README.md` 和构建产物的忽略规则，再把链接加入上表。所有工具共用根目录的 Git 仓库。

<details>
<summary>首次推送到自己的 GitHub 空仓库</summary>

如果本地仓库还没有 `origin`，在 GitHub [创建空仓库](https://github.com/new)，命名为 `ricky-tools`，跳过 README、.gitignore 和许可证初始化。已配置 GitHub SSH 认证时，将下方的 `你的用户名` 换成实际账号，在仓库根目录执行以下命令。

```sh
git remote add origin git@github.com:你的用户名/ricky-tools.git
git push -u origin main
```

通过 `git clone` 下载的仓库通常已有 `origin`，可用 `git remote -v` 核对。详见 [GitHub 的本地仓库导入说明](https://docs.github.com/zh/migrations/importing-source-code/using-the-command-line-to-import-source-code/adding-locally-hosted-code-to-github)。

</details>
