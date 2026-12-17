# #1920 数据到达后仍显示上一轮「凭据读取超时」

日期：2026-12-17｜分支：`1920-clear-stale-error`｜代码提交：`65abbe0`｜验收档：B
环境：macOS 27.2.1 (26B131)、Xcode 27.3、Apple Silicon、Debug 构建（`CODE_SIGNING_ALLOWED=NO`）

## 1. 根因

两处状态叠加，且没有被成功结果清理：

1. `TokenTrackerViewModel.credentialTimeouts` 只在启动读钥匙串时写入一次，之后任何一次成功取数都不清除；
   `ProviderCardView` 又无条件把该集合渲染成横幅，于是卡片有数据时横幅仍在。
2. 刷新失败时 `refreshAll()` 用 `UsageData.error(...)` 覆盖 `usageData`，上一次成功的数据被丢弃，
   失败态和数据态只能二选一，无法表达「本次失败但上次成功」。

## 2. 改动

- `TokenTracker/Models/UsageData.swift:149` 新增互斥枚举 `ProviderLoadState`（`idle` / `reading` / `ok` / `failed`）。
- `UsageData.swift:157` 新增卡片呈现 `ProviderCardStatus`（`loading` / `fresh` / `stale` / `unavailable`）；
  `apply`（`:172`）成功时写数据并置 `ok`，失败时只置 `failed`、保留上次数据；
  `cardStatus`（`:187`）保证失败与数据不同屏：有旧数据 → `.stale`，无数据 → `.unavailable`。
- `TokenTracker/ViewModels/TokenTrackerViewModel.swift:20` 用 `providerStates` 取代 `credentialTimeouts`；
  刷新前后经 `ProviderLoadState.apply` 统一落状态（`:399`、`:418`）。
  启动钥匙串超时也走同一状态（`:276`），但不会覆盖已经 `ok` 的 provider。
- `TokenTracker/Views/ProviderCardView.swift:52` 按 `cardStatus` 渲染：`.stale` 显示 `上次更新于 X`，
  `.unavailable` 才显示失败横幅。
- `TokenTracker/Views/SettingsView.swift:343` 同步「连接状态」：失败但保留旧数据时显示
  `刷新失败，上次更新于 X`，不再误报「已连接 ✓」。
- 状态栏置灰同步纳入 `failed` 状态（`TokenTrackerViewModel.swift:84`、`:97`、`:103`）。

## 3. 验证

```sh
scripts/test_provider_state.sh
# Provider state tests passed: timeout→success clears the banner, success→failure keeps stale data with its timestamp
scripts/test_minimax_quota.sh
# MiniMax quota tests passed: ...
scripts/test_secret_store.sh
# SecretStore tests passed
xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
# ** BUILD SUCCEEDED **
```

新增单测 `Tests/ProviderStateTests.swift`（脚本 `scripts/test_provider_state.sh`）覆盖：

- 先超时、后成功：`failed` → `ok`，`cardStatus == .fresh`，数据存在，横幅消失。
- 先成功、后失败：数据与 `fetchedAt` 原样保留，`cardStatus == .stale(lastUpdated:)`，不再出现失败横幅。
- 无历史数据的失败：`cardStatus == .unavailable(message:)`。
- 未取过数的 provider：`cardStatus == .loading`。

## 4. 验收截图（fixture 渲染，非实拍）

`docs/reports/1920-states.png`

由 `scripts/render_menu_preview.sh build/DerivedData/Build/Products/Debug/TokenTracker.app /tmp/tokentracker-preview.png`
渲染真实 `ProviderCardView` 后裁切（`sips -c 1110 720 --cropOffset 1495 36`），样例数据非线上数据。
图中自上而下：

1. MiniMax 卡：5h 99% / 7d 75%，有数据、无任何超时横幅（对应本次验收项）。
2. DeepSeek 卡：无历史数据 + `failed` → 只显示 `凭据读取超时，用量暂不可用`。
3. DeepSeek 卡：有上次数据 + `failed` → 只显示数据与 `上次更新于 2026年12月17日 20:26`，无横幅。

## 5. 已知限制（与本次改动无关）

- **新构建读登录钥匙串会 `errSecAuthFailed`（-25293）。** 本机登录钥匙串条目的 ACL 绑定的是
  已安装旧构建的 ad-hoc cdhash（`7f993a…`）。同 service/account、相同 bundle id、关闭交互的探针
  （`SecKeychainSetUserInteractionAllowed(false)`）返回 `status=-25293 hasData=false`；
  重新编译/重签后 cdhash 变化即失去 ACL 授权。这是 ad-hoc 签名环境的既有行为，不是本次改动引起。
- 因此无法在不弹窗、不修改钥匙串 ACL 的前提下用新构建实拍「有真实数据」的卡片；
  按协调者决定采用 fixture 渲染，钥匙串 ACL 未做任何修改，也未触发授权弹窗。
- 本机 `/Applications/TokenTracker.app`（旧构建，pid 89834）仍能读到实时数据，但那是旧代码，
  不能用于验证本次修复；新构建的健康钥匙串成功读取路径本次未在真机实测。
