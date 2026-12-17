# TokenTracker

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-blue" alt="macOS">
  <img src="https://img.shields.io/badge/Swift-5.9-orange" alt="Swift">
  <img src="https://img.shields.io/github/license/wakeyoo/TokenTracker" alt="License">
</p>

TokenTracker 是一款 macOS 菜单栏应用，用于聚合查询和展示各 AI 平台的 API Token 用量和额度。

## 功能特性

- **Codex 订阅额度** - 由单一取数脚本在线读取 5h/周额度，失败回退本机会话快照；应用只读统一 JSON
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

Codex 无需 API Key：`scripts/codex-usage.py` 是唯一取数入口，在线调用 `codex app-server` 的 `account/rateLimits/read`，失败时回退本机会话快照，并把统一 JSON 写到 `/tmp/tokentracker/codex-usage.json`。应用只读该文件；唯一的定时刷新者是 launchd 任务 `com.tokentracker.codex-usage`（用 `scripts/install-codex-usage-agent.sh` 安装）。卡片会标注「在线（HH:MM）」或「本机快照（HH:MM）」，菜单栏以 `~` 标记过期数据；本机快照可能来自不同账号/工作区，不能当作实时额度或 API 余额。详见 [docs/codex-usage.md](docs/codex-usage.md)。

工程审查与访问边界已在本地评估，相关细节不随仓库发布。

## 许可证

MIT License - 详见 [LICENSE](LICENSE) 文件。品牌 SVG 来源于 CodexBar，许可见 [CodexBar-LICENSE.txt](docs/CodexBar-LICENSE.txt)。
