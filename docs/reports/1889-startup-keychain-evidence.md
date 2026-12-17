# #1889 启动卡在钥匙串读取：修前/修后证据（v2，评审补证）

日期：2026-12-17｜分支：`1889-startup-keychain`｜代码提交：`6cdce8a`（本次补证只改 `docs/` 与证据文件）
环境：macOS 27.2.1 (26B131)、Xcode 27.3、Apple Silicon、Debug 构建、ad-hoc 签名

## 0. 结论与覆盖边界

- 状态栏项在进程启动后 **163–204ms** 创建（两次实跑），创建完成后才开始钥匙串读取。
- 两次实跑的 `sample` 中，主线程都停在 `NSApplication` 事件循环；`SecItemCopyMatching` 只出现在
  `com.apple.root.utility-qos` 后台线程。
- 默认 5s 截止只降级发生挂起的 provider；Codex 数据不经过钥匙串，在钥匙串仍阻塞时照常显示。
- **本次真机运行只覆盖“钥匙串不可用/读取超时”路径。钥匙串健康时读取成功的路径只有单元测试覆盖
  （`MemoryBackend`），没有在真机或签名构建上实测**；详见第 6 节。

## 1. 复跑命令（本次实际执行）

### 1.1 构建与签名

```sh
xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
codesign --force --deep --sign - build/DerivedData/Build/Products/Debug/TokenTracker.app
```

### 1.2 Run A：默认 5s 截止

```sh
APP=build/DerivedData/Build/Products/Debug/TokenTracker.app
BIN="$APP/Contents/MacOS/TokenTracker"
env -u TOKENTRACKER_KEYCHAIN_TIMEOUT "$BIN" > /tmp/1889-run-a.app.log 2>&1 &
PID=$!
sleep 2
ps -o lstart= -p "$PID"
sample "$PID" 1 -mayDie -file /tmp/1889-run-a.sample.txt     # 采样 1s，默认间隔 1ms
```

### 1.3 Run A 的菜单栏截图绑定（同一 pid）

```sh
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) \
  to get {description, position, size} of menu bar item 1 of menu bar 2"
/usr/bin/date "+%Y-%m-%d %H:%M:%S.%N %z"
screencapture -x -R "-1047,-590,174,32" /tmp/1889-run-a-menubar2.png
```

### 1.4 日志

```sh
/usr/bin/log show --last 10m --info --style compact \
  --predicate "processID == $PID AND subsystem == \"com.tokentracker\""
```

### 1.5 Run B：零超时注入

```sh
TOKENTRACKER_KEYCHAIN_TIMEOUT=0 "$BIN" > /tmp/1889-run-b.app.log 2>&1 &
PID=$!
sleep 2
ps -o lstart= -p "$PID"
sample "$PID" 1 -mayDie -file /tmp/1889-run-b.sample.txt     # 采样 1s，默认间隔 1ms
```

### 1.6 单元测试与降级卡片渲染

```sh
scripts/test_secret_store.sh
scripts/render_menu_preview.sh build/DerivedData/Build/Products/Debug/TokenTracker.app /tmp/tokentracker-preview.png
```

## 2. Run A 运行元数据（默认 5s）

| 项 | 值 |
|---|---|
| 代码提交 | `6cdce8a` |
| 二进制 | `build/DerivedData/Build/Products/Debug/TokenTracker.app`（ad-hoc） |
| 启动命令 | 1.2 节，未设置 `TOKENTRACKER_KEYCHAIN_TIMEOUT` |
| 进程 pid | **21120** |
| 启动时间 | **2026-12-17 18:46:37.521 +0800**（sample 头 `Launch Time`） |
| 状态栏就绪 | **2026-12-17 18:46:37.725**，日志行 `[com.tokentracker:Startup] status item ready` |
| 启动 → 状态栏 | **204ms** |
| sample 命令/参数 | `sample 21120 1 -mayDie -file ...`，时长 1s，间隔 1ms |
| sample 时刻 | **18:46:39.604**（启动后 2.08s） |
| 主线程 `SecItemCopyMatching` | **0** 帧 |
| 后台钥匙串线程 | 2 个 `com.apple.root.utility-qos` 线程停在 `SecItemCopyMatching` |
| 超时日志 | **18:46:43.116** `Keychain read timed out for 2 provider(s)`（就绪后 5.39s） |
| 状态项 AX | `Codex: ~5h 75% / ~7d 2%（快照过期或数据不可用）` 等；position `-1047,-587`，size `174,24` |
| 截图时刻 | 18:46:46.449、18:47:01.727（进程仍为 pid 21120） |
| 截图文件 | `docs/reports/1889-menubar.png`，sha256 `bca27cd7…3aa5bc` |

sample 片段（原始文件 `docs/reports/1889-samples/run-a-default-timeout.sample.txt`）：

```
com.apple.main-thread
  -[NSApplication run]
    -[NSApplication(NSEventRouting) nextEventMatchingMask:...]
      ... __CFRunLoopServiceMachPort / mach_msg2_trap        ← 事件循环

Thread_361433  DispatchQueue_10: com.apple.root.utility-qos
  SecretStore.raceWithTimeout
  SecretStore.read(for:timeout:)
  SecItemCopyMatching (in Security)
```

## 3. 修前 sample（根因）

来源：master `dcab760`（`6cdce8a` 的父提交），相同构建/签名步骤。

| 项 | 值 |
|---|---|
| 进程 pid | **50274** |
| 启动时间 | **18:32:31.749** |
| sample 命令/参数 | `sample 50274 2 -mayDie`，时长 2s，间隔 1ms |
| sample 时刻 | **18:32:44.304**（启动后 12.56s，仍卡住） |
| 结果 | 主线程停在 `loadProviders → SecretStore.read → SecItemCopyMatching`，不返回 |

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

原始文件：`docs/reports/1889-samples/pre-fix-hang.sample.txt`。

## 4. Run B 运行元数据（`TOKENTRACKER_KEYCHAIN_TIMEOUT=0`）

| 项 | 值 |
|---|---|
| 进程 pid | **22110** |
| 启动时间 | **18:47:10.046** |
| 状态栏就绪 | **18:47:10.209**（`status item ready`，启动后 **163ms**） |
| 超时日志 | **18:47:10.270** `Keychain read timed out for 7 provider(s)` |
| sample 命令/参数 | `sample 22110 1 -mayDie -file ...`，时长 1s，间隔 1ms |
| sample 时刻 | **18:47:12.089**（启动后 2.04s） |
| `SecItemCopyMatching` | 主线程 **0** 帧，全文件 **0** 次（零超时不发起读取） |

原始文件：`docs/reports/1889-samples/run-b-injected-timeout.sample.txt`、`run-b.log.txt`。

降级卡片「凭据读取超时，用量暂不可用」由预览程序渲染同一份 `ProviderCardView`
（`docs/reports/1889-timeout-card.png`），**是 fixture 渲染，不是 App 内实拍**；命令见 1.6 节。

## 5. 截图与 Run A 的绑定

`1889-menubar.png` 来自第 2 节的同一次运行：

- 截图前用 System Events 按 **pid 21120** 取得状态项位置 `(-1047,-587)`、尺寸 `174×24`；
- 该次状态项在副屏菜单栏（全局坐标含负值），所以截图命令是 `screencapture -x -R "-1047,-590,174,32"`；
- 截图时间 18:46:46 / 18:47:01 均晚于 `status item ready`（18:46:37.725）与超时日志（18:46:43.116），
  且当时进程仍为 pid 21120；
- 图中显示的 `~5h 75% / ~7d 2%` 与 `/tmp/tokentracker/codex-usage.json` 一致，说明这是真实运行截图而非 mock。

## 6. 覆盖边界（写给读者的事实）

- **钥匙串健康时读取成功：只有单元测试覆盖。** `Tests/SecretStoreTests.swift` 的 R6 用例用
  `MemoryBackend` / `BlockingBackend` 验证返回值、超时和降级，没有接触真实登录钥匙串。
- 本机真实 `SecItemCopyMatching` 在 ad-hoc 构建下始终挂起（修前修后都一样，修后只是移到了后台并加截止），
  因此**没有观察到一次真实的成功读取**；“健康钥匙串”路径未在真机或签名构建上实测。
- App 实测覆盖的是：默认 5s 超时（Run A，2 个已有条目挂起）、零超时注入（Run B，7 个 provider 全部降级）、
  主线程不进钥匙串、Codex 数据在钥匙串阻塞时照常显示。
- 单测无法覆盖真实 `KeychainBackend` 的成功返回与 ACL 交互；建议合并后由协调者做一次签名构建的真机 smoke。

## 7. 原始产物

| 文件 | 内容 |
|---|---|
| `docs/reports/1889-samples/pre-fix-hang.sample.txt` | 修前 pid 50274 的 sample 原文（sha256 `4c4d9591…c2fd6`） |
| `docs/reports/1889-samples/run-a-default-timeout.sample.txt` | Run A pid 21120 的 sample 原文（sha256 `f7484d03…37966`） |
| `docs/reports/1889-samples/run-b-injected-timeout.sample.txt` | Run B pid 22110 的 sample 原文（sha256 `6f10d26e…b7ac2`） |
| `docs/reports/1889-samples/run-a.log.txt` | Run A 的 Startup/Credentials 日志原文 |
| `docs/reports/1889-samples/run-b.log.txt` | Run B 的 Startup/Credentials 日志原文 |
| `docs/reports/1889-menubar.png` | Run A 同 pid 的菜单栏截图（sha256 `bca27cd7…3aa5bc`） |
| `docs/reports/1889-timeout-card.png` | 降级卡片 fixture 裁切（非实拍） |

## 8. 已知残留（评审提出，不阻断）

- 超时只结束等待，底层 `SecItemCopyMatching` 不可取消，线程继续阻塞；`startCredentialLoad` 的一次性 guard
  保证每进程最多一批，代价有界。
- 首次轮询在 +0.1s 以空 key 取一次数，凭据回填后的单 provider 重取存在被整批结果覆盖的窄窗口；
  健康钥匙串上可能出现短暂 “Invalid API key”，需协调者在真机确认。
