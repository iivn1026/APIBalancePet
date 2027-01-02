# APIBalancePet

在 macOS 菜单栏或 Windows 任务栏旁查看多个 API 账户的余额、消费趋势和预算提醒。两端分别使用 SwiftUI 和 WinUI 3。

[English guide](#english-guide)

- v1.0.0：Windows 端桌宠（Python 实现）。
- v3.0.0：两端均为状态栏设计，使用各平台原生框架重写（macOS SwiftUI 菜单栏应用、Windows WinUI 3 任务栏余额条）。
- v3.1.0：新增 DeepSeek 余额查询；修复多个连接时后添加的账号导致其它账号无法刷新（只剩一个能刷新）的问题。
- v3.1.1：macOS 端改为 arm64 + x86_64 通用二进制（lipo 合并，Intel 与 Apple 芯片原生运行）；Windows 端无功能变化。
- v3.2.0：新增 OpenRouter、消费趋势、日月预算提醒和可用天数估算，改进多账户刷新与旧余额提示。

## 功能

- **余额卡片**：钱包余额、Key 剩余额度或订阅额度，多个连接分别显示，不混合不同货币。
- **DeepSeek**：内置 DeepSeek 预设（地址 `https://api.deepseek.com`，路径 `/user/balance`）。DeepSeek 只提供余额（CNY / USD 的 `total_balance`，已含赠送额度），不提供模型用量。
- **OpenRouter**：预设查询账户剩余额度（USD）。组织账户需要管理密钥或组织管理员创建的密钥。
- **趋势与预算**：按连接和币种查看今日、本月消费、7 天或 30 天趋势、可用天数和预算进度。
- **菜单栏 / 余额条**：macOS 菜单栏图标旁显示当前余额；Windows 托盘上方常驻胶囊，低于阈值时变粉。
- **模型用量**：每个连接的模型名称、Token 数与实际花费；用量缺失时显示“未提供”。
- **自动刷新**：默认 300 秒，可设置 60～86400 秒；刷新失败时保留上次结果并标注。
- **多连接**：独立名称、地址、接口路径、Key、阈值，可单独停用。
- **本机保存**：macOS 使用登录钥匙串，Windows 使用 DPAPI；配置文件从不包含明文 Key。

## 使用

### macOS（要求 macOS 14 及以上）

1. 启动后菜单栏出现钱包图标，图标旁显示所选连接的余额（例如 `24.84 USD`）。
2. 点击图标打开余额面板；点击“管理连接…”打开设置窗口，从“预设”选择 DeepSeek 或 OpenRouter，或用 + 添加自定义 HTTPS 地址。填写 API Key 并保存。
3. 在连接的“显示”里勾选“菜单栏显示此连接”，菜单栏即显示该连接。

菜单栏文本：金额保留两位小数，小于 0.01 的非零余额保留四位；刷新失败时在金额后加 `!`，尚未查询显示 `—`。

### Windows（要求 Windows 11，64 位）

1. 解压后运行 `APIBalancePet.exe`，屏幕右下角出现余额条。
2. 左键单击展开余额面板；右键选择“设置…”添加连接（可从“预设”选择 DeepSeek 或 OpenRouter，再填写 API Key）；拖动可移动位置（重新启动后保持）。
3. 设置里勾选“任务栏余额条显示此连接”，余额条即显示该连接。

预览模式使用模拟数据、不读取配置：`APIBalancePet.exe --preview`。

### 刷新与消费记录

刷新失败或超过刷新间隔时，卡片会标记“旧结果”并显示上次成功时间。首次查询失败显示 `—`，可点击“重试”。系统唤醒后会重新检查刷新时间。保存新间隔后立即重新计时，同一连接正在刷新时会合并请求。

在账户卡片展开“趋势与预算”。用鼠标或键盘选择柱形可查看日期和金额。短线代表零消费，空白代表数据缺失。本月合计旁会列出已记录天数。

- **实际消费**。选择当日范围时，兼容接口需返回与请求日期一致的 `usage.start` 和 `usage.end`，以及与余额币种相同的 `usage.total.actual_cost` 和 `usage.total.unit`（缺省 USD）。新累计值覆盖当天旧值。模型列表和多日汇总只按所属窗口展示。
- **估算消费**。同一来源、币种和余额类型的相邻样本中，下降额计为估算，余额增加后重新计量。两次采样之间余额增加可能抵消消费。跨日差额单列，确认的当日实际费用优先于当天估算。
- **预计可用天数**。取最近七个已结束自然日中的完整可比日。至少有三天、日均消费大于零且余额有限时，用余额除以日均消费，向下取整，小于一天显示 `<1 天`。

### 启用预算提醒

在连接设置的“消费预算”中选择计价单位，填写正数日预算或月预算。macOS 先打开“启用预算提醒”，保存后按提示授权。Windows 填写金额并保存即可启用，可在系统通知设置中管理权限。预算默认关闭，单项留空可停用该周期。

每个账户和币种在本地自然日、自然月首次达到 80% 和 100% 时各提醒一次。同次跨越两档只提醒最高档，已提醒的档位跨重启保留。估算值会标注，刷新失败或结果过期时暂停新提醒。系统通知不可用时仍可在卡片查看预算状态。

## 接口兼容性

本项目支持兼容下述 JSON 结构的余额接口，**不是任意服务商都通用**。能调用模型的 API Key，不一定有余额或模型统计查询权限。更换接口路径不会自动适配不同的认证方式或响应结构。

请求方式：

```http
GET /v1/usage
Authorization: Bearer <在本机填写的 API Key>
Accept: application/json
```

启用用量显示时，会附加 `start_date`、`end_date` 和 `days` 参数。关闭后，仅查询配置的余额路径，不附加这些统计参数。请求仅允许 HTTPS，超时为 20 秒，不跟随重定向。

DeepSeek 连接使用其官方 `GET https://api.deepseek.com/user/balance`（`Authorization: Bearer <API Key>`），不附带日期参数；响应 `balance_infos[].total_balance` 的字符串金额与 `currency`（CNY / USD）直接读取，多个币种同时返回时以前一条为准、不混算。DeepSeek 接口不返回模型用量。

OpenRouter 预设使用 `GET https://openrouter.ai/api/v1/credits`，以 `data.total_credits - data.total_usage` 计算剩余额度。接口同时返回 `grant_credits` 和 `grant_usage` 时，加上尚未使用的赠送额度。赠送额度可能有使用限制。此接口只返回账户额度，无模型用量。详见 [OpenRouter Credits API](https://openrouter.ai/docs/api/api-reference/credits/get-remaining-credits)。

兼容响应示例（全部为模拟数据）：

```json
{
  "isValid": true,
  "mode": "unrestricted",
  "balance": 12.34,
  "unit": "USD",
  "model_stats": [
    {
      "model": "example-model",
      "total_tokens": 1024,
      "actual_cost": 0.001
    }
  ]
}
```

也支持把上述内容包在顶层 `data` 对象中。

| 字段 | 显示逻辑 |
| --- | --- |
| `balance` | 钱包余额，优先显示；可以为 0 |
| `mode: quota_limited` + `remaining` 或 `quota.remaining` | Key 剩余额度，不等于账户钱包 |
| `remaining` + 订阅信息 | 订阅剩余额度；订阅的 `-1` 显示为不限额 |
| `model_stats[].model` / `model_name` | 模型名称 |
| `model_stats[].total_tokens` | Token 总量；缺失显示“未提供” |
| `model_stats[].actual_cost` | 实际花费，按兼容接口约定显示 USD；缺失显示“未提供” |

不会把 `cost` / `total_cost` 标价字段当成实际扣费，也不会把缺失值伪装成零。接口不返回模型统计时，余额仍可正常显示。

### 用量时间范围的限制

设置里可以关闭用量明细，或选择近 24 小时、7 天、30 天。

当前支持的接口按日期返回模型汇总，不能据此确定最后一笔请求的模型、精确请求时间或逐笔花费：

- **近 24 小时**：以今日汇总展示，气泡明确注明“非滚动 24 小时”。
- **近 7 天 / 30 天**：包含今天的 7 / 30 个自然日，并显示实际起止日期。
- 日期按本机日期生成，服务端如何解释日界取决于站点；站点时区不同可能造成边界差异。
- 模型行保留接口返回顺序，不表示最近调用顺序。服务端若忽略筛选参数，客户端无法保证其统计范围正确。

## 本机数据与隐私

消费记录按连接、来源和币种分别保存，刷新时保留最近 90 个本地自然日。改名保留记录，更换接口或密钥会重新统计。展开“趋势与预算”，点击底部的清除按钮并确认，可清除该连接所有币种的消费记录并保留预算设置。

macOS：

```text
~/Library/Application Support/APIBalancePet/settings.json   # 连接信息（不含 Key）
~/Library/Application Support/APIBalancePet/finance.json    # 本机消费记录
登录钥匙串 · 服务 APIBalancePet · 账户为连接 ID                 # API Key
```

Windows：

```text
%LOCALAPPDATA%\APIBalancePet\settings.json   # 连接信息（Key 为 DPAPI 密文）与余额条位置
%LOCALAPPDATA%\APIBalancePet\spending.json   # 本机消费记录和提醒状态
```

- 不上传图片或配置，不添加开机启动，不发送遥测。
- 查询时仅向用户配置的地址发送 Key；请自行确认填写的站点地址。
- macOS 首次启动会尝试从旧 Python 菜单栏版读取钥匙串中的 Key；Windows 旧版的 DPAPI 密钥不会自动迁移。
- 删除 `settings.json` 可重置配置（macOS 再在钥匙串中删除 `APIBalancePet` 条目）。

## 源码与构建

仓库结构：

```text
fixtures/ 双端测试共用的模拟响应、消费和预算用例
macos/    SwiftUI 菜单栏应用（Swift Package）
windows/  WinUI 3 应用（C# / XAML）与核心单元测试
tools/    本机 VirtualBox 虚拟机辅助脚本
```

### macOS

```sh
cd macos
swift test --skip LegacyMigrationTests   # 跳过涉及登录钥匙串的迁移测试
./build.sh --dmg                        # dist/：通用 .app、ZIP、DMG、SHA256SUMS.txt
.build/apple/Products/Release/APIBalancePet --preview --smoke-test
```

`build.sh` 用 `swift build -c release --arch x86_64 --arch arm64` 编译两个架构，再用 `lipo -create` 合并为通用可执行文件，产物名为 `APIBalancePet-3.2.0-macOS-universal.zip` / `APIBalancePet-v3.2.0-macOS-universal.dmg`。安装后可用 `lipo -archs /Applications/APIBalancePet.app/Contents/MacOS/APIBalancePet` 确认输出 `x86_64 arm64`。

`--preview --capture panel|settings|menubar <path>` 可把界面离屏渲染成 PNG，用于检查布局。

### Windows

WinUI 3 只能在 Windows 上构建。推送到 `main` 或手动运行 GitHub Actions `windows` 工作流即可得到 `APIBalancePet-3.2.0-win-x64.zip` 与校验文件；本地 Windows 环境：

```powershell
cd windows
dotnet test tests/ApiBalancePet.Tests.csproj
dotnet publish src/APIBalancePet.Windows.csproj -c Release -r win-x64 --self-contained true -p:Platform=x64 -o out
```

## English guide

APIBalancePet displays API balances in the macOS menu bar (SwiftUI, macOS 14+) or a draggable Windows taskbar pill (WinUI 3, Windows 11 x64). Select a connection for the compact display and click it to see all accounts. Each card distinguishes wallet balances, key quotas and subscription limits. Unlimited subscriptions are excluded from spending projections.

### Connect an account

Open **管理连接** on macOS or right-click the Windows pill and choose **设置**. Under **预设**, select DeepSeek or OpenRouter, enter the API key and save. Use **+** for compatible custom HTTPS endpoints. Each connection has its own low-balance threshold and can be disabled independently.

- DeepSeek queries `/user/balance` and uses the first returned currency and total balance.
- OpenRouter queries `/api/v1/credits` in USD, including remaining grants when both grant fields are present. Organization accounts require a management key or an admin-created key. Both presets report balances only.
- Generic endpoints accept Bearer authentication and the JSON format shown above. Optional model rows show tokens and actual costs for the requested date range. Disable usage details to omit the date parameters.

The default refresh interval is 300 seconds, adjustable from 60 to 86,400 seconds. A failed or overdue refresh marks the last successful balance as stale. An initial failure shows a dash. Use **重试** to retry. The app checks deadlines after wake.

### Spending and alerts

Expand **趋势与预算** to see today, the current month and a 7- or 30-day chart. Select a bar by mouse or keyboard to inspect a date. A short line means zero and a gap means missing data. A confirmed same-day `usage.total.actual_cost` in the balance currency replaces that day's estimate when `usage.start` and `usage.end` match the requested date. Repeated totals and rolling usage windows are never added together.

Estimates count drops between comparable balances. Increases reset the baseline and can mask spending between samples. Drops across midnight are shown separately. Days remaining use the balance divided by average daily spending, rounded down. The calculation requires at least three comparable completed days in the previous seven, a positive average and a finite balance.

Budgets are off by default. In **消费预算**, choose a currency and enter positive daily or monthly limits. On macOS enable **启用预算提醒** and allow notifications when prompted. Windows enables the budget on save. Thresholds of 80% and 100% are tracked across restarts by account, currency and local day or month. Crossing both at once sends only the higher alert. Estimates are labeled. Stale results suppress alerts. The card shows the budget status even when system notifications are unavailable.

### Local storage and builds

Keys use the macOS login keychain or Windows DPAPI. The app keeps 90 local calendar days of history per connection, source and currency in `finance.json` (macOS) or `spending.json` (Windows) alongside `settings.json`. Renaming preserves history. Changing endpoints or keys starts a new history. The clear action under **趋势与预算** removes all currencies for that connection and retains budget settings.

Both test suites use the same synthetic JSON files under `fixtures/`. The build commands above produce a universal macOS app and a Windows x64 build on their respective platforms. Pass `--preview` to inspect sample accounts.

## 许可证

项目源码采用 [MIT License](LICENSE)，允许使用、修改和分发，需保留版权声明与许可文本。
