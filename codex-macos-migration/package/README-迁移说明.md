# Codex 能力迁移到 macOS

本迁移包用于把 Windows 上的本地 Codex 能力安装到另一账号使用的 macOS 环境。它包含个人 skills、全局 `AGENTS.md`、可移植设置和项目会话归档 Hook，不包含登录凭据、聊天记录、记忆、附件、缓存或账号权限。

## 安装前

1. 在目标 Mac 安装并启动 Codex，使用新账号登录一次后退出 Codex。
2. 确认终端可运行 `python3 --version`，版本需为 3.11 或更高。
3. 把 `课题1uptoDate研究` 项目放到 Mac 上，并记下项目的绝对路径。
4. 解压本迁移包，不要只在 ZIP 预览窗口中运行脚本。

## 预览安装

在终端进入解压后的目录，先执行：

```bash
python3 install.py --project-root "/Users/你的用户名/项目路径/课题1uptoDate研究" --dry-run
```

`--dry-run` 只列出计划操作，不写入文件。

## 正式安装

确认预览路径正确后执行：

```bash
python3 install.py --project-root "/Users/你的用户名/项目路径/课题1uptoDate研究"
```

安装器会：

- 备份目标机已有的相关配置到 `~/.codex-migration-backups/<时间戳>/`；
- 安装两套 skill 目录，并用符号链接共享内容相同的 skills；
- 合并可移植设置，同时保留 Mac Codex 自动生成的运行时配置；
- 安装项目级会话归档 Hook；
- 在 `~/.codex/migration-manifest.sha256` 写入已安装文件校验清单。

## 安装后必须完成

1. 启动 Codex，确认当前登录的是目标账号。
2. 为自定义模型服务 `https://api.cheng.pink` 单独配置目标账号使用的 API key。迁移包中没有任何密钥。
3. 检查 Browser、Chrome、Computer Use 和 Visualize 插件是否已由 Mac Codex 安装并启用；迁移包只携带启用偏好，不携带插件缓存。
4. 打开 `课题1uptoDate研究` 项目，在 Hook 管理界面审核并信任 `.codex/hooks.json`。
5. 如需使用 `chat2excel`，编辑 `~/.codex/config.toml` 中的 `/PATH/TO/chat2excel/mcp-service-1.0.0.jar`，确认 Java 与 JAR 可用后再把 `enabled` 改为 `true`。

## 验证

在项目内完成一轮对话后，检查：

```text
课题1uptoDate研究/session-records/README.md
课题1uptoDate研究/session-records/sessions/*.md
```

如需手工补跑某个会话：

```bash
python3 .agents/skills/project-session-log/scripts/archive_session.py \
  --project-root "$PWD" \
  --session-id "会话 ID"
```

## 恢复

安装前的文件位于 `~/.codex-migration-backups/<时间戳>/`。目录备份为 ZIP，单文件按原路径保存。恢复前先退出 Codex，再从对应时间戳目录还原所需文件。

## 不会迁移的内容

- Codex/ChatGPT 登录状态、订阅、模型权限和云端数据；
- API key、OAuth token、浏览器登录状态或插件授权；
- 会话、记忆、附件、日志、数据库和缓存；
- Windows 运行时路径、通知程序、信任哈希和平台专属设置。
