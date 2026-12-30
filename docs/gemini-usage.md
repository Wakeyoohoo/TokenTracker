# Gemini / antigravity 用量接入

## 数据源优先级

1. `orca account list --json` 的 `result.rateLimits.antigravityAccounts[]`：本机 Orca 管理的 antigravity 账号，每项含 `accountId`、`email`、`active`、`selected` 与 `rateLimits{session,weekly,buckets[],updatedAt,status,error}`；`result.rateLimits.inactiveAntigravityReads[]` 列出当前未读取的账号（如 `status=not-read`）。
2. 回退到本机 `agy usage --output-format json`（单账号，原行为）：`orca` 不存在、命令失败、JSON 非法或没有 antigravity 账号时静默回退，不报错。
3. 两者都取不到有效额度时抛出“无数据”，卡片显示 `—`，不会把缺失值写成 0。

- Orca 的历史序列缓存 `~/Library/Application Support/orca/orca-usage-readings.json` 不是实时取数入口，不作数据源。
- `agy` 通过 `/usr/bin/env agy` 启动并补上 Homebrew 常见路径；`orca` 通过 `/usr/bin/env orca` 启动并补上 `/Applications/Orca.app/Contents/Resources/bin` 等路径，不依赖 GUI 进程的 PATH。

## 字段与归一化

### Orca 多账号

`antigravityAccounts[]` 按账号分节，卡片展示账号名（完整 email，缺失时取 accountId 前 8 位）与「当前使用」标记（`active` 或 `selected`）。`rateLimits.buckets[]` 按 `group` 归并为模型组，当前实测有 `Gemini Models` 和 `Claude and GPT models`：

| 字段 | 含义 | TokenTracker 映射 |
| --- | --- | --- |
| `group` | 模型组名 | 分组明细标题 |
| `windowMinutes` | `300` 或 `10080`（缺失时按 `id` 的 `-5h`/`-weekly` 后缀） | 5 小时 / 7 天窗口 |
| `usedPercent` | 已用百分比，0...100 | 剩余百分比 = `100 - usedPercent` |
| `resetsAt` | 重置时间（毫秒） | 卡片重置倒计时（转成秒） |
| `updatedAt` | 最后读取时间（毫秒） | 「缓存读数 · 最后读取 HH:MM」 |

- 可读判定只看账号自身 `rateLimits`：`status == "ok"` 且 `session`/`weekly` 或 `buckets` 有有效读数；`inactiveAntigravityReads[]` 只是提示，不清空、不覆盖这份读数。
- 只有 `rateLimits` 缺失、`status != "ok"` 或没有任何有效读数时才显示「未读取」；只有 inactive 条目的账号同样显示占位。
- 每个可读账号按 `rateLimits.updatedAt` 显示「缓存读数 · 最后读取 HH:MM」；卡片底部「刷新」是 App 拉取时间，不代表额度刚更新。
- 顶层 5h/7d 与菜单栏摘要取当前 `active` 账号（其次 `selected`）的 `Gemini Models` 组，不会因为 active 缺数就改取别的账号。

## 菜单栏

- 单账号 / agy 回退保持两行：`5h XX%` 与 `7d XX%`（9.5pt，状态栏高 22pt）。
- 多账号时 Gemini 块横向两列，每列两行、统一 9.5pt、不含任何账号首字母前缀：第 1 列是 active 账号的 `5h XX%` / `7d XX%`，第 2 列是第一个其他账号的 `5h XX%` / `7d XX%`（无数据时为 `5h —` / `7d —`），列间画 1px 细分隔线（α=0.12、高 12pt）。
- 账号超过 2 个时菜单栏最多显示 2 列（active + 第一个其他账号），其余账号在点击下拉的卡片里按账号分节查看。
- 状态栏高度仍是 22pt；tooltip / VoiceOver 文字包含两列内容。

### agy 回退

命令输出的 `command.data.groups[]` 是模型组，每组 `buckets[]` 使用：

| 字段 | 含义 | TokenTracker 映射 |
| --- | --- | --- |
| `window` | `5h` 或 `weekly` | 5 小时 / 7 天窗口 |
| `remaining_fraction` | 剩余比例，0...1 | 剩余百分比；0 是有效值 |
| `reset_time` | ISO 8601 重置时间，可缺省 | 卡片重置倒计时 |

单账号路径保持原卡片：5h/7d 剩余量与可展开的“模型额度明细”。这里展示的是 antigravity 订阅额度，不是 Gemini API Key 的账单或 token 消耗。

## 刷新与登录态

- 每次 TokenTracker 刷新先执行一次 `orca account list --json`（超时 10 秒），没有可用账号时再执行 `agy usage`（超时 30 秒）；沿用应用轮询设置，默认 5 分钟。
- 不需要 API Key；`agy` 使用本机当前登录态，查询需要网络。不能强制 `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`，否则会切换到不同的凭据存储并使系统默认登录态失效。

## 验证

- `scripts/test_gemini_usage.sh`：覆盖 Orca 2 账号 fixture（active 与 inactive+ok 各一）、inactive 名单不覆盖 rateLimits、session/weekly 无 buckets、非 ok/无数据占位、菜单栏双列无前缀与最多两列上限、orca 失败/空返回回退 agy、既有 agy 解析、0% 与无数据。
- `TOKENTRACKER_GEMINI_LIVE_TEST=1 scripts/test_gemini_usage.sh`：本机实机取数解析出 2 个账号。
- `scripts/test_codex_usage.sh`、`test_fetch_retry.sh`、`test_minimax_quota.sh`、`test_provider_state.sh`、`test_secret_store.sh`：全部通过。
- Debug 构建：`** BUILD SUCCEEDED **`。
- `scripts/render_menu_preview.sh <app> screenshots/gemini-usage-preview.png`：完整预览与布局断言通过，含多账号有数/未读取两态与 4 provider 菜单高度。
