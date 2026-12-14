# Codex 在线额度（任务 1294）

## 结果

Codex 卡片改为在线优先：只读 `~/.codex/auth.json`，调用
`GET https://chatgpt.com/backend-api/wham/usage`，解析 5h / 7d 剩余与重置时间；
凭据缺失、网络错误、401/非 200 或响应结构变化时回退本机会话快照。

代码提交：`38494a6`（分支 `1294-codex-usage`）。

## 改动位置

| 位置 | 内容 |
|------|------|
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:6` | 在线优先 provider（注册在 `.codexLocal`，保持原配置 id 与 UI 路径） |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:37` | 只读 auth.json，校验 `auth_mode=chatgpt`、token 与 8 天内的 `last_refresh` |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:52` | Bearer 请求、10s 超时、无 Cookie/缓存 |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:79` | 非 200 只返回状态码，不读响应体 |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:88` | 严格解析 `plan_type`、`rate_limit.primary_window`、`secondary_window` |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:146` | 在线失败后组装本地快照；两者都失败才显示错误 |
| `TokenTracker/Providers/CodexOnlineQuotaProvider.swift:168` | 5 分钟在线尝试闸门（轮询/手动刷新都不会缩短） |
| `TokenTracker/Models/UsageData.swift:82` | `CodexQuotaSource`、来源徽标与时间格式 |
| `TokenTracker/Providers/ProviderRegistry.swift:12` | 用在线 provider 替换本地 provider 的注册 |
| `TokenTracker/Views/ProviderCardView.swift:241` | 在线/本机来源状态与徽标 |
| `TokenTracker/Views/ProviderCardView.swift:245` | 显示「在线（HH:MM）」或「本机快照（HH:MM）」 |
| `TokenTracker/Views/SettingsView.swift:233` | 设置页改为在线优先/回退说明 |
| `Tests/CodexOnlineTests.swift` | 37 条断言：正常解析、缺字段、异常 JSON、401、凭据校验、回退、来源标注、5 分钟闸门 |
| `scripts/test_codex_online.sh` | 在线 provider 测试入口 |

## 请求示例（脱敏）

```http
GET https://chatgpt.com/backend-api/wham/usage HTTP/1.1
Authorization: Bearer <redacted>
User-Agent: TokenTracker
OpenAI-Beta: codex-1
originator: tokentracker
ChatGPT-Account-Id: <redacted>
```

响应只取：

```json
{
  "plan_type": "plus",
  "rate_limit": {
    "primary_window": {"used_percent": 0, "limit_window_seconds": 18000, "reset_at": "<ts>"},
    "secondary_window": {"used_percent": 54, "limit_window_seconds": 604800, "reset_at": "<ts>"}
  }
}
```

本机实测（2026-12-14）：HTTP 200，在线来源，5h 剩余 100%，7d 剩余 46%。

## 验证

- `./scripts/test_codex_local.sh` 通过
- `./scripts/test_codex_online.sh` 通过
- `./scripts/test_minimax_quota.sh` 通过
- `xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Release -sdk macosx -derivedDataPath build build` → BUILD SUCCEEDED
- `./scripts/render_menu_preview.sh build/Build/Products/Release/TokenTracker.app screenshots/codex-online-preview.png` 通过

## 截图

- `screenshots/codex-online-preview.png`：同一张图内同时展示「本机快照（HH:MM）」和「在线（HH:MM）」两种卡片
- `screenshots/codex-online-preview-dark.png`：深色模式

未 push、未安装。
