# Codex macOS 账号能力迁移

这个目录用于把当前 Windows 环境中的本地 Codex 能力安装到另一台 macOS 电脑，并由另一个 GPT/Codex 账号使用。

迁移内容包括个人 skills、全局 `AGENTS.md`、可移植 Codex 设置，以及本项目的跨平台会话归档 Hook。迁移内容不包括登录凭据、API key、聊天记录、记忆、附件、缓存或账号权限。

## 推荐：克隆仓库后直接安装

在目标 Mac 上克隆本仓库：

```bash
git clone https://github.com/derrickCcc/uptoDate-Research.git
cd uptoDate-Research/codex-macos-migration/package
```

先预览安装：

```bash
python3 install.py \
  --project-root "$(cd ../.. && pwd)" \
  --dry-run
```

确认路径无误后正式安装：

```bash
python3 install.py \
  --project-root "$(cd ../.. && pwd)"
```

这里的项目路径自动指向当前克隆的 `uptoDate-Research` 仓库根目录。安装前请先在 Mac 上安装 Codex、用目标账号登录一次，并确认 `python3 --version` 为 3.11 或更高。

## 备用：下载 ZIP

`downloads/codex-macos-account-migration.zip` 是同一安装包的压缩版本。下载并解压后，在解压目录运行 `install.py`。可使用同目录的 `.sha256` 文件核对下载完整性。

## 安装后

1. 重新打开 Codex，确认使用的是目标账号。
2. 为 `https://api.cheng.pink` 单独配置新账号使用的 API key；仓库中不包含密钥。
3. 在 Codex 中检查 Browser、Chrome、Computer Use、Visualize 插件是否已安装并启用。
4. 打开本仓库，在 Hook 管理界面审核并信任项目根目录现有的 `.codex/hooks.json`。
5. `chat2excel` MCP 默认禁用；只有在 Mac 上配置好 Java 和 JAR 路径后才能启用。

完整说明见 [`package/README-迁移说明.md`](package/README-迁移说明.md)。
