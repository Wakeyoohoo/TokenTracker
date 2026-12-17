# 1856 Codex 额度：单一取数入口 + TokenTracker 接入

日期：2026-12-17｜分支：`1856-codex-quota`（基线 `master`）｜未 push

## 结果

- 新增唯一取数脚本 `scripts/codex-usage.py`：先调 `codex app-server` 的 `account/rateLimits/read`，CLI 缺失、超时、协议错误或响应不完整时回退本机会话快照；输出统一 JSON 到固定路径 `/tmp/tokentracker/codex-usage.json`。
- TokenTracker 的 Codex provider 改为只读该 JSON（`CodexUsageFileProvider`），删除原先的在线 provider 与本机会话解析 provider；应用不再读 `auth.json`、不再发起 Codex 网络请求、不再扫描 `~/.codex/sessions`。
- 唯一定时刷新者是 launchd 任务 `com.tokentracker.codex-usage`（模板 `packaging/com.tokentracker.codex-usage.plist`，默认 300s，通过 `scripts/install-codex-usage-agent.sh` 安装）。应用自身轮询只重新读取文件，不触发取数。
- 删除被替代的 `CodexLocalProvider.swift`、`CodexOnlineQuotaProvider.swift`、两份旧测试和旧测试脚本，避免两套解析并存。

## R1–R4 落点

| R | 落点 |
|---|------|
| R1 单一取数脚本 | `scripts/codex-usage.py:1`；在线调用 `scripts/codex-usage.py:65`（`rpc_rate_limits`），映射 `scripts/codex-usage.py:120`（`api_window`），快照回退 `scripts/codex-usage.py:251`（`read_snapshot`） |
| R2 固定路径 | 默认 `/tmp/tokentracker/codex-usage.json`（`scripts/codex-usage.py:23`）；原子写入 `scripts/codex-usage.py:275`（`write_output`） |
| R3 TokenTracker 读 JSON | `TokenTracker/Providers/CodexUsageFileProvider.swift:29`（读文件）、`:38`（解析）、`:62`（组装 `CodexQuotaSnapshot`）；注册在 `TokenTracker/Providers/ProviderRegistry.swift:12` |
| R4 单一刷新者 | `packaging/com.tokentracker.codex-usage.plist:1`（`StartInterval` 300）；安装器 `scripts/install-codex-usage-agent.sh:1`（先 `bootout` 再 `bootstrap`，只保留一个任务）；说明 `docs/codex-usage.md:1` |

## C1：脚本输出与 `account/rateLimits/read` 原文逐字段对得上

为排除两次调用之间 `resetsAt` 滑动，用 `TOKENTRACKER_CODEX_BIN` 指向一个 `tee` 包装器，让脚本实际调用的同一次响应落盘：

```bash
cat > "$ev/codex" <<'EOF'
#!/bin/sh
exec /opt/homebrew/bin/codex "$@" | tee "$TOKENTRACKER_RAW_DUMP"
EOF
chmod +x "$ev/codex"
TOKENTRACKER_RAW_DUMP="$ev/raw.jsonl" TOKENTRACKER_CODEX_BIN="$ev/codex" \
  TOKENTRACKER_CODEX_USAGE_PATH="$ev/codex-usage.json" scripts/codex-usage.py
```

原始响应 `id==2`（`result.rateLimits`，省略 `accountId` 等身份字段）：

```json
{
  "limitId": "codex",
  "primary":   {"usedPercent": 0,  "windowDurationMins": 300,   "resetsAt": 1797513526},
  "secondary": {"usedPercent": 98, "windowDurationMins": 10080, "resetsAt": 1797735491},
  "credits":   {"hasCredits": false, "unlimited": false, "balance": "0"},
  "planType": "plus"
}
```

脚本输出：

```json
{"source": "api", "sampledAt": "2026-12-17T08:18:47Z", "fiveHour": {"usedPct": 0, "resetsAt": 1797513526}, "weekly": {"usedPct": 98, "resetsAt": 1797735491}, "credits": {"balance": "0", "availableCount": 1}, "plan": "plus"}
```

逐字段对照（`jq` 同一次响应）：

| 字段 | 原始响应 | 脚本输出 |
|------|----------|----------|
| fiveHour.usedPct | 0（`primary.usedPercent`） | 0 |
| fiveHour.resetsAt | 1797513526（`primary.resetsAt`） | 1797513526 |
| weekly.usedPct | 98（`secondary.usedPercent`） | 98 |
| weekly.resetsAt | 1797735491（`secondary.resetsAt`） | 1797735491 |
| credits.balance | "0"（`credits.balance`） | "0" |
| credits.availableCount | 1（`rateLimitResetCredits.availableCount`） | 1 |
| plan | "plus"（`rateLimits.planType`） | "plus" |
| source | 调用成功 | "api" |

`sampledAt` 为本次读取时刻；`windowDurationMins` 由输出字段名固定（`fiveHour`=300、`weekly`=10080，`TokenTracker/Providers/CodexUsageFileProvider.swift:11`）。

## C2：停 codex 时回退快照

用 `TOKENTRACKER_CODEX_BIN=/nonexistent/codex` 模拟 CLI 不可用（与断网/停 codex 走同一回退分支）：

```bash
TOKENTRACKER_CODEX_BIN=/nonexistent/codex \
TOKENTRACKER_CODEX_USAGE_PATH="$ev/codex-usage.json" scripts/codex-usage.py
```

stderr（退出码 0）：

```text
在线取数失败（codex CLI 不存在），已回退本机快照
```

输出：

```json
{"source": "snapshot", "sampledAt": "2026-12-16T14:55:58Z", "fiveHour": {"usedPct": 25.0, "resetsAt": 1797447003}, "weekly": {"usedPct": 98.0, "resetsAt": 1797735491}, "credits": {"balance": null, "availableCount": null}, "plan": null}
```

对应的本机会话事件原文：

```json
{"timestamp":"2026-12-16T14:55:58.092Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":25.0,"window_minutes":300,"resets_at":1797447003},"secondary":{"used_percent":98.0,"window_minutes":10080,"resets_at":1797735491}}}}
```

`source=snapshot`；`sampledAt`（`2026-12-16T14:55:58Z`）就是该事件时间（截断到秒），不是取数时刻；两个窗口数值与事件一致。快照事件不含 credits/plan，故为 `null`。

## C3：TokenTracker 读取路径与字段

| 项 | 位置 |
|----|------|
| 路径常量 | `TokenTracker/Providers/CodexUsageFileProvider.swift:10` → `/tmp/tokentracker/codex-usage.json` |
| 路径覆盖（测试用） | `TokenTracker/Providers/CodexUsageFileProvider.swift:16`（仅接受绝对路径） |
| 读文件 | `TokenTracker/Providers/CodexUsageFileProvider.swift:30` |
| `source` → `.online`/`.local` | `TokenTracker/Providers/CodexUsageFileProvider.swift:45`、`:78` |
| `sampledAt` → `observedAt` | `TokenTracker/Providers/CodexUsageFileProvider.swift:49`、`:63` |
| `fiveHour`/`weekly` → 5h/7d 窗口 | `TokenTracker/Providers/CodexUsageFileProvider.swift:53`、`:54`、`:68` |
| 5h/7d 窗口宽度 | `TokenTracker/Providers/CodexUsageFileProvider.swift:11`、`:12` |
| 文件缺失提示 | `TokenTracker/Providers/CodexUsageFileProvider.swift:29` |
| 注册 | `TokenTracker/Providers/ProviderRegistry.swift:12` |

`credits` 与 `plan` 由脚本提供给其它消费方；TokenTracker 目前不展示，解析时忽略未知字段。字段定义见 `docs/codex-usage.md:18`。

## C4：刷新者只有一处

- 取数进程只有一个：launchd `com.tokentracker.codex-usage`（`packaging/com.tokentracker.codex-usage.plist:1`），`StartInterval` 默认 300s；安装器先卸载旧任务再加载（`scripts/install-codex-usage-agent.sh:18-19`），不会叠加多个任务。
- 应用没有 Codex 取数代码：`CodexUsageFileProvider` 内无 `Process`、`URLSession`、`auth.json`、`sessions` 引用（`grep -rn "Process\|URLSession\|app-server\|sessions" TokenTracker` 的命中只在其它 provider）。
- 应用的通用轮询 `TokenTracker/ViewModels/TokenTrackerViewModel.swift:337` 只调用 `refreshAll` → `ProviderRegistry.fetchUsage`（`:30`）→ 文件读取（`CodexUsageFileProvider.swift:30`）；它不触发上游请求，不构成第二个配额刷新者。
- 其它消费方只读 `/tmp/tokentracker/codex-usage.json`，不再各自轮询（`docs/codex-usage.md:16`）。

## 验证

- `./scripts/test_codex_usage.sh` → `Codex usage-file checks passed: api/snapshot sources, windows, staleness labels, schema errors, path override`
- `xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Release -sdk macosx -derivedDataPath build build CODE_SIGNING_ALLOWED=NO` → `** BUILD SUCCEEDED **`
- `plutil -lint` 渲染后的 launchd plist → `OK`
- C1/C2 实跑输出见上。

## 风险与边界

- `/tmp` 在重启后清空；launchd `RunAtLoad` 会在登录后立即重建文件，应用在文件出现前显示提示而不是伪造数据。
- 快照模式没有 credits/plan（会话事件不提供），字段为 `null`，应用不据此推断余额。
- 脚本找不到 codex 且没有快照时以非零退出，保留上一份 JSON；不会写半份或空数据。
- 未安装 launchd 任务时文件不会自动更新，应用会提示文件缺失/数据过期；安装命令：`scripts/install-codex-usage-agent.sh`。

未 push、未合并、未安装 launchd 任务（仅验证模板与脚本）。
