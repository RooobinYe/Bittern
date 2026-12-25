# 命令

- 编译：`xcodebuild -project Bittern.xcodeproj -scheme Bittern -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`
- 测试：`xcodebuild test -project Bittern.xcodeproj -scheme Bittern -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO`
- 规则检查：`bash scripts/check-rules.sh`（自动校验分层、client 创建位置与测试隔离，CI 同步运行）
- 模拟器测试（日常默认使用真实持仓）：不要加 `CODE_SIGNING_ALLOWED=NO`（否则模拟器缺 entitlements 导致 Keychain 报 `-34018`），构建安装后运行 `bash scripts/use-real-holdings.sh [设备名]`；`BITTERN_DEMO=1` 演示截图仅用于外部展示，见 `demo-screenshot` skill

# 约定

- 金融数据 quick to fail：不用 0、默认值或估算代替缺失数据，不静默丢弃持仓；只支持单一币种，不跨币种相加也不做换算（理由见 `CONTEXT.md`）
- 术语和业务含义以 `CONTEXT.md` 为准，与代码不一致时先指出来
- 分层：`Domain/` 只依赖 Foundation；client 只在 `App/AppDependencies.swift` 创建，界面从 environment 取 `PortfolioRepository` 和 `LogoSource`（由 `scripts/check-rules.sh` 校验）

# 注意

- 工程默认隔离是 `MainActor`，要在后台运行的代码需显式标 `nonisolated`
- 测试不要用默认的 `CredentialsStore` 或 `PortfolioCache`（由 `scripts/check-rules.sh` 校验）
