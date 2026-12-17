# #1889 启动路径解耦独立评审（只读）

日期：2026-12-17｜分支：`1889-startup-keychain`（HEAD `6cdce8a`）｜档位：Tier1｜验收档：D
评审对象：`docs/reports/1889-startup-keychain-evidence.md`
方式：只读核对代码 + 复跑命令与原始产物（未改代码、未合并、未 push）

复审命令与结果：

```sh
./scripts/test_secret_store.sh                      # SecretStore tests passed (rc=0)
./scripts/render_menu_preview.sh build/DerivedData/Build/Products/Debug/TokenTracker.app /tmp/1889-review-preview.png
                                                    # wrote fixture preview 792×2484 (rc=0)
/usr/bin/log show --last 20m --info --predicate 'subsystem == "com.tokentracker"' --style compact
ls /tmp/tt-*.sample.txt                             # 实现方留下的原始 sample
```

## 1 状态栏先建：通过

代码顺序与报告一致：`TokenTrackerApp.swift:30` 取 `TokenTrackerViewModel.shared`（`init` 已无钥匙串工作，
`TokenTrackerViewModel.swift:163-168`）→ `:33` 创建 `NSStatusItem` → `:42-44` 才调用 `startCredentialLoad()`
并打 `status item ready`。全仓 `SecretStore.shared` 调用点只有凭据加载
（`TokenTrackerViewModel.swift:209`）与用户保存/删除（`:278`、`:289`、`:291`、`:331`），启动期没有同步钥匙串路径；
`ConfigFileManager.swift:43-45` 的旧迁移也已从主线程移走。

启动日志可复核：`log show` 给出 `18:35:09.128 [Startup] status item ready`；同一进程（pid 61968）的 sample 头
`Launch Time: 2026-12-17 18:35:08.894`（`/tmp/tt-postfix-sample-3s.txt:14`），差值正好 234ms，与报告数字一致。
结论：状态栏创建确实早于任何钥匙串调用。

## 2 钥匙串在后台且有时限：通过（两点残留，不阻断）

并发与截止：`TokenTrackerViewModel.swift:220-227` 用 `withTaskGroup` 为每个 provider 起独立读取；
`SecretStore.swift:145-155` 每次读各自套一层 `raceWithTimeout`（`:210-224`），工作闭包与 `asyncAfter` 定时器
在全局 utility 队列竞争，`RaceGate` 保证只兑现一次（`:216-222`），默认 5s（`TokenTrackerViewModel.swift:43-49`）。
超时只按 provider id 收口到 `credentialTimeouts`（`:245-262`），卡片仅在该 provider 上显示提示
（`ProviderCardView.swift:52-55`）。

运行证据：`/tmp/tt-postfix-sample-3s.txt:25-50` 主线程停在 `NSApplication` 事件循环；`:52-67` 与 `:102-117`
两个 `com.apple.root.utility-qos` 线程同时在 `SecItemCopyMatching`，说明读取确实并发且不占主线程。
`/tmp/tt-timeout2-sample.txt` 中 `SecItemCopyMatching` 命中 0 次；注入运行日志 `18:37:41.856 Keychain read
timed out for 7 provider(s)` 与注册表 8 个内置 provider 去掉 codex 后剩 7 个吻合。
残留一：超时只结束等待，底层调用不可取消，线程继续阻塞（`SecretStore.swift:209` 已注明）；`startCredentialLoad`
一次性 guard（`:201-206`）保证每进程最多一批，属有界代价。残留二：可引用的真机超时日志只有注入运行那条，默认 5s 那次的超时行没有留存，
该机制由注入后端单测覆盖（`Tests/SecretStoreTests.swift:172-184`）。

## 3 codex-usage 不经过钥匙串：通过

三条分支都对上了：凭据读取主动排除 codex（`TokenTrackerViewModel.swift:221`）；保存也不写钥匙串（`:286`）；
数据侧 `CodexUsageFileProvider` 只读 `/tmp/tokentracker/codex-usage.json`（`CodexUsageFileProvider.swift:22-36`，
读文件在 `:30`），经 `ProviderRegistry.swift:12` 注册，`fetchUsageInternal` 只走 registry（`:406-416`）。
注入运行日志的 `7 provider(s)` 也不含 codex，反向印证它不在钥匙串读取集合里。启动轮询在
`TokenTrackerApp.swift:71-74`（+0.1s）先跑，不依赖凭据。

## 4 证据可复现性：部分通过，需补

已核实：

- 234ms：两个输入都在本机可重取——日志行 + sample 头 `Launch Time`（见第 1 条），可精确复算。
- 两次 sample：原始文件 `/tmp/tt-prefix-sample.txt`、`/tmp/tt-postfix-sample-3s.txt` 仍在；报告摘录与原文逐行一致
  （修前 `:97-103` 命中 `TokenTrackerViewModel.swift:153`/`:171`、`SecretStore.swift:100`/`:43`；修后 `:61-67` 命中
  `SecretStore.swift:217`/`:151`）。修前 sample 在启动 12.5s 后仍卡在 `SecItemCopyMatching`
  （launch 18:32:31.749 → sample 18:32:44.304），根因成立。
- 超时卡：按报告命令重跑成功，产物 792×2484；仓库里的 792×330 是该 fixture 的裁切，属预览程序渲染，
  **不是 App 内实拍**（报告第 73-74 行已如实说明）。
- 菜单栏图：含 Finder/第三方菜单项，且 `usedPct 25/98 → 剩余 75%/2%` 与 `/tmp/tokentracker/codex-usage.json` 吻合，
  可判定为真截图而非 mock。

缺口：

1. 报告没给 234ms、两次 sample、截图的完整命令（只有 `sample <pid>` 字样），也没写运行元数据（PID、Launch Time、
   是否设置 `TOKENTRACKER_KEYCHAIN_TIMEOUT`），照报告文字无法逐步重跑。
2. 原始 sample 与日志只存在 `/tmp`，未入库；`docs/reports` 里的 PNG 没有记录对应进程/时刻。菜单栏图文件时间
   18:38:51 晚于 234ms 那次进程退出（18:36:21），报告“此时钥匙串线程仍阻塞”无法从产物本身坐实（复制时间可解释，
   但无法自证）。

## 5 遗留判断：不构成阻断

“健康钥匙串读取成功”只有注入后端单测（`Tests/SecretStoreTests.swift:162-170`），没有真机实测，**不构成阻断**：
本次改动只在读路径外包了一层异步/截止，真实 `KeychainBackend.read` 与 `SecItemCopyMatching`（`SecretStore.swift:69`）
未改动；新代码的失败模式是有界的 5s 降级加卡片提示，不会回到卡死主线程；成功、截止、零超时、迁移超时四条
注入用例均通过。建议合并后补一次签名构建的真机 smoke（Debug ad-hoc 构建读真实钥匙串会被 ACL 挡住，无法覆盖此路径）。

另有一个单测覆盖不到的窄窗口值得在真机确认：首次轮询在 +0.1s 以空 key 取一次数，`refreshAll` 在全部结束后整批写回
（`TokenTrackerViewModel.swift:373-403`）；凭据回填触发的单 provider 重取在 `:266-269`，若它先完成，存在被整批结果
覆盖的窗口。空 key 会立即失败（如 `DeepSeekProvider.swift:8-10`），窗口很窄，但健康路径上可能出现短暂的
“Invalid API key”，需真机观察。

## 结论

**需补（补证据后可合入）**。五条功能核对中 1/2/3 通过，5 不阻断；缺口集中在第 4 条：报告缺复跑命令与运行标注、
原始 sample 未入库、超时卡是 fixture 渲染而非 App 实拍。补上这些证据即可合入，无需改代码逻辑。
