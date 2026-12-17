# #1889 启动卡在钥匙串读取：修前/修后证据

日期：2026-12-17｜分支：`1889-startup-keychain`｜环境：本机 macOS 27.2.1，ad-hoc 签名 Debug 构建

## 根因

`TokenTrackerApp.body` 在 `applicationDidFinishLaunching` 之前创建
`TokenTrackerViewModel.shared`，其 `init` 同步调用 `loadProviders()` 与
`migrateLegacyDefaults()`。主线程停在 `SecItemCopyMatching`，状态栏项没有机会创建。

## 修前 sample（主线程）

`sample <pid>`，改动前同一份源码构建并 ad-hoc 签名启动：

```
com.apple.main-thread
TokenTrackerViewModel.().init()          TokenTrackerViewModel.swift:153
TokenTrackerViewModel.loadProviders()    TokenTrackerViewModel.swift:171
SecretStore.read(for:)                   SecretStore.swift:100
KeychainBackend.read(account:)           SecretStore.swift:43
SecItemCopyMatching (in Security)
...
mach_msg2_trap (in libsystem_kernel.dylib)   ← 一直不返回
```

## 改动

- `TokenTrackerViewModel.init` 不再访问 Keychain；`loadProviders()` 只读
  UserDefaults 与 provider 配置文件。
- `AppDelegate` 在创建状态栏项之后才调用 `startCredentialLoad()`。
- 每个 provider 的 Keychain 读取在后台队列执行，5s 截止；超时返回
  `SecretReadOutcome.timedOut`，不会阻塞主线程或其它 provider。
- 超时的 provider 在卡片上显示「凭据读取超时，用量暂不可用」。
- codex-usage 不经过 Keychain，启动轮询照常先跑。

## 修后 sample（主线程与钥匙串线程分离）

```
com.apple.main-thread
-[NSApplication run]
  -[NSApplication(NSEventRouting) nextEventMatchingMask:...]
    mach_msg2_trap                       ← 正常事件循环

Thread_180490  DispatchQueue_10: com.apple.root.utility-qos
  closure #1 in closure #1 in SecretStore.raceWithTimeout  SecretStore.swift:217
  SecretStore.read(for:timeout:)                           SecretStore.swift:151
  SecItemCopyMatching (in Security)
```

主线程栈中没有 `SecItemCopyMatching`；钥匙串调用只出现在 `com.apple.root.utility-qos`。

## 启动耗时

启动后主线程在 0.1s 内进入事件循环，状态栏项创建时间为：

```
Launch Time: 2026-12-17 18:35:08.894 +0800
[com.tokentracker:Startup] status item ready 2026-12-17 18:35:09.128
```

约 234ms。菜单栏截图见 `1889-menubar.png`；此时钥匙串线程仍阻塞，Codex 数据已显示。

## 超时降级注入

以 `TOKENTRACKER_KEYCHAIN_TIMEOUT=0` 启动（零表示跳过读取、直接超时）：

```
[com.tokentracker:Startup]     status item ready                    18:37:41.779
[com.tokentracker:Credentials] Keychain read timed out for 7 provider(s)  18:37:41.856
sample 主线程 SecItemCopyMatching 命中数：0
```

卡片文案由菜单栏预览程序用同一份 `ProviderCardView` 渲染，见
`1889-timeout-card.png`（复现：`scripts/render_menu_preview.sh <built .app> <out.png>`）。

## 测试

`scripts/test_secret_store.sh` 通过；新增用例覆盖：后台读取正常返回、
阻塞后端 0.2s 截止返回 `timedOut` 且不等待阻塞调用、零超时直接降级、
迁移超时返回 nil。
