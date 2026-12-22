# TokenTracker

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-blue" alt="macOS">
  <img src="https://img.shields.io/badge/Swift-5.9-orange" alt="Swift">
  <img src="https://img.shields.io/github/license/wakeyoo/TokenTracker" alt="License">
</p>

TokenTracker 是一款 macOS 菜单栏应用，用于聚合查询和展示各 AI 平台的 API Token 用量和额度。

## 功能特性

- **Codex 订阅额度** - 刷新触发单一取数脚本在线读取 5h/周额度，失败回退本机会话快照并保留旧数据
- **品牌图标** - 菜单栏采用单色品牌图标与两行指标，卡片和设置列表同步展示
- **菜单栏常驻** - 点击顶部菜单栏图标快速查看各平台消耗情况
- **多平台支持** - 支持 OpenAI、DeepSeek、MiniMax 等主流模型提供商（Anthropic/Gemini 需手动输入）
- **本地存储** - API Key 存储在本地配置中
- **自定义 Provider** - 支持通过配置添加任意第三方 API
- **后台轮询** - 支持自定义刷新频率和开机自启

## 平台支持

| Provider | 支持状态 |
|----------|---------|
| Codex 订阅额度 | ✅ 单一取数脚本，在线优先、失败回退本地快照 |
| OpenAI API 用量 | ✅ |
| DeepSeek | ✅ |
| MiniMax | ✅ |
| 自定义 API | ✅ |

## 环境要求

- macOS 14.0 (Sonoma) 或更高版本
- Xcode 15 或更高版本

## 本机签名（固定自签名证书）

ad-hoc 签名（`codesign -s -`）每次构建的 CDHash 都会变，而钥匙串条目的 ACL 绑定旧 CDHash，
新构建读 API Key 就会得到 `errSecAuthFailed(-25293)`。本项目改用一张固定的本机自签名证书
`TokenTracker Local Signing`：签名身份固定后，同一份构建产物重签出的 CDHash 不变，
钥匙串授权可以持续复用。

```bash
# 1. 创建或复用证书（可重复执行；已存在则直接复用）
scripts/setup-signing-identity.sh

# 2. 构建（关闭 Xcode 签名）并用固定 identity 重签
xcodebuild -project TokenTracker.xcodeproj -scheme TokenTracker -configuration Debug \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
scripts/sign-app.sh build/DerivedData/Build/Products/Debug/TokenTracker.app

# 3. 安装
rm -rf /Applications/TokenTracker.app
ditto build/DerivedData/Build/Products/Debug/TokenTracker.app /Applications/TokenTracker.app
```

`scripts/package_dmg.sh` 打包时也会自动走同一条签名路径。

- **证书在哪**：`~/Library/Keychains/tokentracker-signing.keychain-db`，私钥只存在本机钥匙串。
  脚本把该钥匙串的随机密码写到
  `~/Library/Application Support/TokenTrackerSigning/keychain-password`（权限 0600）。
- **为什么不入库**：私钥一旦入库，任何拿到仓库的人都能以这个身份签名，稳定签名也就失去了意义。
  仓库里只有固定的 CN 字符串和脚本，没有任何证书、私钥、p12 或钥匙串密码。
- **续期**：证书有效期 10 年。需要更换时执行 `scripts/setup-signing-identity.sh --reset`；
  新证书会改变 designated requirement，需要重新授权一次。
- **换机器**：在新机器重新执行 `scripts/setup-signing-identity.sh` 生成新证书即可；
  不要拷贝 p12 或私钥，也不要把钥匙串文件放进仓库。新证书同样需要一次钥匙串授权。
- **首次授权**：从 ad-hoc 构建切换过来时，已有 API Key 条目的 ACL 仍只认旧 CDHash，
  第一次读取会弹出一次钥匙串授权；选择「始终允许」后，同一产物的后续构建/重装不再询问。
- **限制**：这张证书没有加入系统信任设置，只用于本机 codesign，不能替代 Developer ID 做分发；
  钥匙串 ACL 认的是代码签名本身，改代码导致 CDHash 变化后仍会再要求授权一次。

## 快速开始

```bash
# 克隆项目
git clone https://github.com/wakeyoo/TokenTracker.git
cd TokenTracker

# 打开项目
open TokenTracker.xcodeproj
```

在 Xcode 中配置签名后，按 `Cmd + R` 运行。

详细编译说明请参考 [编译指南](docs/README.md)。

## 使用说明

1. 启动应用后，点击菜单栏的 📊 图标
2. 点击齿轮图标进入设置
3. 启用需要的平台并填入 API Key
4. 点击"测试连接"验证配置

Codex 无需 API Key：`scripts/codex-usage.py` 是唯一取数入口，在线调用 `codex app-server` 的 `account/rateLimits/read`，失败时回退本机会话快照，并把统一 JSON 写到 `/tmp/tokentracker/codex-usage.json`。App 刷新会先运行随包携带的同一脚本（10 秒超时），再读取该文件；脚本失败时保留旧快照并提示「在线取数失败，已用本机快照」。后台定时取数仍由 launchd 任务 `com.tokentracker.codex-usage`（用 `scripts/install-codex-usage-agent.sh` 安装）负责。卡片会标注「在线（HH:MM）」或「本机快照（HH:MM）」，菜单栏以 `~` 标记过期数据；本机快照可能来自不同账号/工作区，不能当作实时额度或 API 余额。详见 [docs/codex-usage.md](docs/codex-usage.md)。

工程审查与访问边界已在本地评估，相关细节不随仓库发布。

## 许可证

MIT License - 详见 [LICENSE](LICENSE) 文件。品牌 SVG 来源于 CodexBar，许可见 [CodexBar-LICENSE.txt](docs/CodexBar-LICENSE.txt)。
