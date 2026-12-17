# #1922 改用固定自签名证书（CDHash 稳定）

日期：2026-12-17｜分支：`1922-stable-signing`｜验收档：B
环境：macOS 27.2.1 (26B131)、Xcode 27.3、Apple Silicon、Debug/Release 本机构建

## 1. 改动

- `scripts/setup-signing-identity.sh:1` 创建或复用固定 CN 的代码签名证书
  `TokenTracker Local Signing`。证书与私钥只写本机钥匙串
  `~/Library/Keychains/tokentracker-signing.keychain-db`；随机钥匙串密码写
  `~/Library/Application Support/TokenTrackerSigning/keychain-password`（0600）。
  已存在 identity 时直接复用；`--reset` 删除旧 keychain 后重建。
- `scripts/sign-app.sh:1` 用该 identity 对 app bundle 重签（`codesign --force --deep
  --timestamp=none`），并输出 `CDHash` 与 designated requirement。
- `scripts/package_dmg.sh:70` 构建改为 `CODE_SIGNING_ALLOWED=NO`，`:81` 在打包前调用
  `sign-app.sh`，不再走 ad-hoc 重签。
- `README.md:36` 写明证书创建/复用、构建/安装、续期、换机器与不入库原因；
  `docs/README.md:39` 在原有 Apple Team 签名说明旁补充本机固定证书路径。
- 未修改 Xcode 工程签名设置、业务代码和任何已有 API Key 钥匙串条目。

## 2. 验收：连续两次构建 CDHash 一致

Release（打包路径），每次构建后执行 `scripts/sign-app.sh` 并安装到 `/Applications`：

```sh
xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Release \
  -sdk macosx -derivedDataPath build/ReleaseDD CODE_SIGNING_ALLOWED=NO build
scripts/sign-app.sh build/ReleaseDD/Build/Products/Release/TokenTracker.app
ditto build/ReleaseDD/Build/Products/Release/TokenTracker.app /Applications/TokenTracker.app
codesign -dvvv /Applications/TokenTracker.app
```

| 构建 | 安装后 `/Applications/TokenTracker.app` 的 `CDHash` |
|------|----------------------------------------------------|
| 第 1 次 | `be1c69a2ac518c42cceb3e5788cbe334f3e7cd67` |
| 第 2 次 | `be1c69a2ac518c42cceb3e5788cbe334f3e7cd67` |

两次 `codesign -dvvv` 全量输出除 `Signed Time` 外逐行相同：

```text
$ diff <(grep -v '^Signed Time=' /tmp/tt-installed-build1-codesign.txt) \
       <(grep -v '^Signed Time=' /tmp/tt-installed-build2-codesign.txt)
（无输出；即除 Signed Time 外逐行相同）
```

关键行（两次相同）：

```text
Identifier=com.tokentracker.monitor
CodeDirectory v=20400 size=4593 flags=0x0(none) hashes=137+3 location=embedded
CDHash=be1c69a2ac518c42cceb3e5788cbe334f3e7cd67
Authority=TokenTracker Local Signing
TeamIdentifier=not set
designated => identifier "com.tokentracker.monitor" and certificate leaf = H"63ea07d2168c8b410d736aeaec8a2f0a915a2879"
```

Debug 路径同样验证过：连续两次构建 + 重签的 `CDHash` 都是
`99ce43361cbfb16afc1bf03e3383e7387723870f`。

证书本身可重复执行：第二次运行 `scripts/setup-signing-identity.sh` 输出
`Reusing existing identity: TokenTracker Local Signing`；在隔离 `HOME` 下另测了
`--reset` 重建路径。

## 3. 验收：钥匙串 ACL 复用条件

真实 API Key 条目（`service=com.tokentracker.keys`）的 ACL 仍只允许旧 ad-hoc 签名，
切换后的第一次读取必须人工点一次「始终允许」。无头环境无法完成点击，按非目标要求也未改动
这些条目，因此改用受控探针验证 ACL 的复用条件：

- 探针位于 `/tmp/tt-probe-1922`（不入库），固定路径、固定 identity
  `com.tokentracker.signing-probe`，编译两个内容不同的二进制 A/B。
- A（`CDHash=c7fddb5425d20f730aee547e54c4c5ceb0b90dac`）创建测试条目：
  `add status=0`。
- 同路径覆盖为 B（`CDHash=a7cecd68bd59c827a7a25fbfd6df334e597e6df8`）后读取：
  `read status=-25293`；换回 A 同 CDHash 读取：`read status=0 value=probe-VARIANT_A`。

结论：这张自签名证书未加入系统信任，钥匙串 ACL 认的是代码签名本身。**CDHash 相同**是
复用授权的前提；本次两次构建满足该条件。反过来说，任何改变 CDHash 的代码改动仍会再要求
授权一次。若要求跨代码改动也免授权，需要另做一次用户级 code-signing 信任设置，属于安全
设置变更，本次未做。

## 4. 人工待办

- 新构建已安装到 `/Applications/TokenTracker.app`（`CDHash=be1c69a2…`），但旧进程
  `89834` 仍运行安装前的旧二进制（未杀进程，避免无提示中断用户使用）；
  下次启动新构建时，读取已有 API Key 会弹一次授权，选「始终允许」即可。
- 安装前旧应用备份：`/tmp/TokenTracker-adhoc-backup.app`。
- 首次启动的授权与随后「再构建不再询问」的实机确认，需要人工点击完成。

## 5. 仓库卫生

- `git ls-files` 中无 `.p12/.pem/.key/.keychain-db` 等证书或私钥文件；新增代码文件只有两个脚本。
- 证书、私钥、钥匙串密码都在仓库外；密码文件权限为 `-rw-------`。
- 未 push、未合并；未修改 `workspace_config*.json` 与 `module.spec`。
