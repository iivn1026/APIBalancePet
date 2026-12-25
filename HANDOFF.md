# 交接说明（Windows 侧待办）

生成时间：2026-12-16。macOS 上已完成源码、GitHub Release 整理与提交推送；GUI 与打包未在 macOS 上验证。

## 已完成

- 新增 `tray_bar.py`：Windows 任务栏余额条，复用 `balance_pet.py` 的配置/查询逻辑与 `thought_bubble.py` 的云朵气泡。
  - 默认停在工作区右下角（托盘区上方），胶囊常驻显示金额；低于阈值变粉红并标注“余额偏低”。
  - 左键单击展开/收起气泡并刷新；拖动移动，松手后坐标存 `%LOCALAPPDATA%\APIBalancePet\bar.json`。
  - 右键：立即刷新 / 设置… / 退出；设置窗口含 请求地址、接口路径、API Key、刷新间隔、低余额阈值。
  - 自动监听 `settings.json` 变化并重载；`--preview`、`--preview --smoke-test`。
- `build.py` 支持 `--app pet|tray|all`。
- `macos-menu-bar` 已合并进 `main`（2026-12-25）：macOS 菜单栏版（`mac_pet.py`、`mac_accounts.py`、`mac_status.py`、`platform_support.py`）与 Windows 余额条并存，基线记为 v2.0.0。
  - `balance_pet.py` 的 `load_config()` 采用 Windows 侧的严格校验，并按平台分支读取密钥：macOS 读 `keychain_account`，Windows 读 DPAPI `encrypted_key`。
  - `build.py` 双平台：Windows 默认构建桌宠和余额条（`--app` 可选），macOS 构建菜单栏版 `.app`/ZIP（`--dmg` 另出 DMG），版本号统一为 `VERSION = '2.0.0'`。
  - Windows 侧 bundle/master 无新提交，暂不需要重建。
- 新增 `tests/test_tray_bar.py`（4 个用例）；macOS 上 19/20 通过，唯一失败为本机不适用的 Windows DPAPI 用例。
- README 已补充余额条、`bar.json`、打包与测试说明。
- GitHub Release 已整理为两个：
  - `v2.0.0`（macOS Menu Bar Edition）：`APIBalancePet-v2.0.0-macOS-x86_64.dmg`（原 v1.2.1 构建改名，SHA-256 `ed34653eb2323c95b1c44f353d6793c9e265716d968fc288b3e282225807dab7`）+ `SHA256SUMS.txt`，tag 指向 `macos-menu-bar` 分支 `3d92fc1`。
  - `v1.0.0`：Windows 桌宠，资产未动。
  - 已删除：`v1.2.1-macos-menu-bar`、`v1.2.0-macos-menu-bar`、`v1.0.0-macos` 及其 tag。

## Windows 上待办

1. 拉取最新 `main` 并准备环境：

   ```powershell
   git pull
   python -m venv .venv
   .venv\Scripts\python.exe -m pip install -r requirements-build.txt
   ```

2. 跑测试与冒烟：

   ```powershell
   .venv\Scripts\python.exe -m unittest discover -s tests -v
   .venv\Scripts\python.exe balance_pet.py --preview --smoke-test
   .venv\Scripts\python.exe tray_bar.py --preview --smoke-test
   ```

   期望：20 个单测全部通过（含 DPAPI 用例）。

3. 手动验收余额条（重点，macOS 上无法验证 GUI）：

   ```powershell
   .venv\Scripts\python.exe tray_bar.py --preview
   ```

   - 胶囊初始位置在任务栏托盘区上方，圆角透明无杂边，金额与状态点清晰。
   - 单击展开云朵气泡，点击外部/×/Esc 收起；再点胶囊可收起。
   - 拖动后松手，重启程序位置保持；拖到屏幕边缘被限制在工作区内。
   - 右键菜单三项可用；设置窗口校验（非法地址、Key 含空格、间隔越界、负阈值）正常。
   - 低余额：阈值设大后刷新，胶囊与数字变粉红，气泡标签含“余额偏低”。
   - 与桌宠共用配置：先跑 `balance_pet.py` 配好连接并保存，再启动 `tray_bar.py` 应直接显示余额；反之在余额条保存设置后，重启桌宠应读取到同样的连接。
   - `python tray_bar.py`（无 `--preview`）使用真实 `settings.json` 查询一次真实余额。

4. 打包余额条 EXE：

   ```powershell
   .venv\Scripts\python.exe build.py --app tray   # dist\APIBalanceTray.exe + SHA256SUMS.txt
   ```

5. 把 `APIBalanceTray.exe`（及更新的 `SHA256SUMS.txt`）上传到 GitHub `v2.0.0` Release，并在 Release 说明里补充 Windows 任务栏余额条段落：

   ```powershell
   gh release upload v2.0.0 dist\APIBalanceTray.exe dist\SHA256SUMS.txt --clobber
   ```

   （2026-12-25 起 `v2.0.0` 同时覆盖 macOS 菜单栏版与 Windows 余额条；`main` 已包含全部源码。）

## 未验证 / 已知边界

- `tray_bar.py` 的 GUI 未在 Windows 实机运行过：透明色键、工作区定位（`SPI_GETWORKAREA`）、字体度量宽度为首要观察点。
- 气泡复用 `ThoughtBubble`，其定位按 `pet.width/height` 与 `root.winfo_x/y` 计算，已保持与余额条窗口尺寸一致。
- 桌宠与余额条可同时运行，共享 `settings.json`（后保存者覆盖）；两者同时在线会各自按间隔查询接口。
- 桌宠进程不会热重载 `settings.json`（原有行为）；余额条约每秒检测一次文件变化并重载。
- `build.py` 在非 Windows/macOS 上直接退出；Windows EXE 需在 Windows 打包，macOS 应用需在 macOS 打包。
