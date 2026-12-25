---
name: demo-screenshot
description: Launches Bittern in demo mode to capture sanitized screenshots or recordings. Use only for external showcasing, not routine testing.
---

# Demo Screenshot

使用内置示例组合在模拟器上启动 Bittern，**仅用于外部展示截图或录屏**（如 README、文档、公开分享等不能暴露真实持仓的场景）。

> **重要边界**：日常开发、功能验证和本地测试**始终使用真实持仓**（构建带签名的 Debug 包后运行 `bash scripts/use-real-holdings.sh [设备名]`），不要用 `BITTERN_DEMO=1` 替代日常测试。

## 原理说明

- `BITTERN_DEMO=1` 仅在 `#if DEBUG` 构建中生效（见 `Bittern/App/AppDependencies.swift` 与 `Bittern/Features/Shared/DemoPortfolio.swift`）。
- 启动后显示内置示例组合，不读取也不写入模拟器的 Keychain、本地缓存或网络，不会污染日常测试使用的真实持仓数据。

## 操作步骤

### 1. 构建并安装 Debug 版到模拟器

demo 模式不访问 Keychain，因此不需要签名 entitlements（`CODE_SIGNING_ALLOWED=NO` 即可）：

```bash
xcodebuild -project Bittern.xcodeproj \
  -scheme Bittern \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath build/DemoDerived \
  CODE_SIGNING_ALLOWED=NO \
  build

xcrun simctl install booted build/DemoDerived/Build/Products/Debug-iphonesimulator/Bittern.app
```

（将设备名按需替换为当前已启动的模拟器。）

### 2. 以演示模式启动

默认展示在线实时示例组合：

```bash
SIMCTL_CHILD_BITTERN_DEMO=1 \
  xcrun simctl launch --terminate-running-process booted com.robinye.Bittern
```

如需展示特定状态，额外传入 `SIMCTL_CHILD_BITTERN_DEMO_STATE`（对应 `DemoScenario`）：

| `BITTERN_DEMO_STATE` | 展示状态 |
|---|---|
| `live`（默认） | 在线，立即加载示例组合 |
| `loading` | 有缓存，等待新行情（骨架态） |
| `loading-empty` | 无缓存，等待首次加载（骨架态） |
| `offline` | 断网且有缓存（Stale 灰色数字） |
| `offline-empty` | 断网且无缓存 |
| `attention` | 券商连接已禁用横幅 |
| `rejected` | 无缓存且 SnapTrade 拒绝凭据的错误页 |

示例：

```bash
SIMCTL_CHILD_BITTERN_DEMO=1 \
SIMCTL_CHILD_BITTERN_DEMO_STATE=offline \
  xcrun simctl launch --terminate-running-process booted com.robinye.Bittern
```

### 3. 截图

```bash
xcrun simctl io booted screenshot /path/to/screenshot.png
```

截完外部展示图后，如需恢复同一台模拟器上的日常真实持仓测试，正常重启 App 或重新运行 `bash scripts/use-real-holdings.sh` 即可。
