# Gemini / antigravity 用量接入

## 数据源调查

- `orca --help` 没有 usage/quota 子命令。Orca 应用内实现位于其打包的 `orcad-server.js`：新版调用 `agy usage --output-format json`，旧版使用 `agy -p /usage ...`；TokenTracker 采用新版命令，不支持时明确显示无数据。
- 本机命令为 `/opt/homebrew/bin/agy`，实测版本 1.6.2。TokenTracker 通过 `/usr/bin/env agy` 启动，并补上 Homebrew 常见路径，因此不依赖 GUI 进程的 PATH 是否完整。
- `~/.gemini/antigravity-cli/conversation_summaries.db` 的表用于会话摘要与全文搜索；`cache/` 主要是会话元数据和插件缓存，不作为配额源。日志中可见 `retrieveUserQuotaSummary`，但日志不是稳定结构化接口。
- Orca 的历史序列缓存 `~/Library/Application Support/orca/orca-usage-readings.json` 含 antigravity 百分比点值，但依赖 Orca 已运行且不是实时取数入口，因此只作调查证据，不作 TokenTracker 数据源。

## 字段与归一化

命令输出的 `command.data.groups[]` 是模型组，当前实测有 `Gemini Models` 和 `Claude and GPT models`。每组 `buckets[]` 使用：

| 字段 | 含义 | TokenTracker 映射 |
| --- | --- | --- |
| `window` | `5h` 或 `weekly` | 5 小时 / 7 天窗口 |
| `remaining_fraction` | 剩余比例，0...1 | 剩余百分比；0 是有效值 |
| `reset_time` | ISO 8601 重置时间，可缺省 | 卡片重置倒计时 |
| `id` / `name` | 窗口标识与名称 | 保留原始分组，状态栏优先 Gemini Models |

卡片和状态栏显示 Gemini Models 的 5h/7d 剩余量，展开“模型额度明细”可看两个模型组。这里展示的是 antigravity 订阅额度，不是 Gemini API Key 的账单或 token 消耗。

## 刷新与登录态

- 每次 TokenTracker 刷新执行一次 CLI，超时 30 秒；沿用应用轮询设置，默认 5 分钟。
- 使用本机 agy 当前登录态，不需要 API Key；查询需要网络。不能强制 `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`，否则会切换到不同的凭据存储并使系统默认登录态失效。
- 未安装、未登录、命令失败、JSON 非法或没有有效 bucket 时抛出“无数据”错误，卡片显示 `—`，不会把缺失值写成 0。

## 验证

- `TOKENTRACKER_GEMINI_LIVE_TEST=1 scripts/test_gemini_usage.sh`：Swift provider 实机取数成功，解析出 2 个模型组；固定用例同时覆盖真实 0%、非法比例、无 bucket 和坏 JSON。
- `scripts/test_codex_usage.sh`、`test_fetch_retry.sh`、`test_minimax_quota.sh`、`test_provider_state.sh`、`test_secret_store.sh`：全部通过。
- Release 构建：`** BUILD SUCCEEDED **`。
- `scripts/render_menu_preview.sh ... screenshots/gemini-usage-preview.png`：完整预览与布局断言通过。首轮滚轮事件断言未触发，原命令第二次完整通过，未修改滚动代码。

![Gemini antigravity 用量预览](../screenshots/gemini-usage-preview.png)
