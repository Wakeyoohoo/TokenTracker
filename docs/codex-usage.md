# Codex 额度：单一取数入口

## 结构

```
scripts/codex-usage.py  ──写入──▶  /tmp/tokentracker/codex-usage.json  ──只读──▶  TokenTracker
        │                                    ▲
        ├─ codex app-server                  └─ 其它消费方（只读，不轮询）
        │    account/rateLimits/read
        └─ 失败时：~/.codex/sessions 最新 token_count 事件
```

- **唯一取数者**：`scripts/codex-usage.py`。只有它调用 `codex app-server` 或扫描会话日志。
- **固定输出路径**：`/tmp/tokentracker/codex-usage.json`（原子替换写入）。
- **只读消费**：TokenTracker 的 Codex provider 每次刷新只读该文件，不再访问网络、`auth.json` 或会话日志。
- **唯一定时刷新者**：launchd 任务 `com.tokentracker.codex-usage`（`packaging/com.tokentracker.codex-usage.plist`，默认 300 秒）。TokenTracker 自身的轮询只重新读取文件，不触发取数。

## 输出字段

| 字段 | 说明 |
|------|------|
| `source` | `api`（app-server 在线读取）或 `snapshot`（本机会话快照） |
| `sampledAt` | 数据时刻，UTC ISO 8601。`api` 为读取时刻，`snapshot` 为会话事件时间 |
| `fiveHour.usedPct` / `resetsAt` | 5 小时窗口已用百分比 / 重置时间（Unix 秒） |
| `weekly.usedPct` / `resetsAt` | 7 天窗口已用百分比 / 重置时间（Unix 秒） |
| `credits.balance` / `availableCount` | 余额（原样字符串）与可用重置券数量；快照模式下为 `null` |
| `plan` | 订阅类型；快照模式下为 `null` |

示例：

```json
{
  "source": "api",
  "sampledAt": "2026-12-17T08:11:19Z",
  "fiveHour": {"usedPct": 0, "resetsAt": 1797513079},
  "weekly": {"usedPct": 98, "resetsAt": 1797735491},
  "credits": {"balance": "0", "availableCount": 1},
  "plan": "plus"
}
```

## 运行与安装

```bash
# 手动取数一次（失败自动回退快照）
scripts/codex-usage.py

# 安装唯一的定时刷新任务（默认 300s）
scripts/install-codex-usage-agent.sh [interval-seconds]
```

可用环境变量：`CODEX_HOME`（会话日志根目录）、`TOKENTRACKER_CODEX_USAGE_PATH`（改输出路径，供测试）、`TOKENTRACKER_CODEX_BIN`（指定 codex 可执行文件，供测试模拟 CLI 缺失）。

launchd 模板的 `PATH` 已包含 Homebrew；脚本还会把 `codex` 所在目录前置到子进程 `PATH`（Homebrew 的 codex 包装器需要 `node`）。

取数失败且没有可用快照时脚本以非零退出，保留上一次的 JSON 不覆盖。

## 代码位置

| 位置 | 内容 |
|------|------|
| `scripts/codex-usage.py:1` | 唯一取数脚本（在线 + 快照回退 + 原子写入） |
| `packaging/com.tokentracker.codex-usage.plist:1` | 唯一 launchd 定时任务模板 |
| `scripts/install-codex-usage-agent.sh:1` | 安装/替换该任务（先 bootout 再 bootstrap） |
| `TokenTracker/Providers/CodexUsageFileProvider.swift:7` | 只读 JSON 的 provider |
| `TokenTracker/Providers/CodexUsageFileProvider.swift:10` | 固定路径常量与 `TOKENTRACKER_CODEX_USAGE_PATH` 覆盖 |
| `TokenTracker/Providers/CodexUsageFileProvider.swift:29` | 文件缺失时的提示 |
| `TokenTracker/Providers/ProviderRegistry.swift:12` | 注册只读 provider |

## 测试

```bash
./scripts/test_codex_usage.sh
```
