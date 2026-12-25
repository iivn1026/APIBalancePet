# 发布清单（本地待办，推送需用户确认）

生成时间：2026-12-25。以下改动仅在本地完成，尚未推送；用户明确要求推送前不要执行 `git push` / `gh release upload`。

## 本地已完成

- `main` 已包含全部代码：`0f7f2c9`（合并 `macos-menu-bar`，含 macOS 菜单栏版与 Windows 余额条）。
- `macos-menu-bar` 上合并了 Windows 侧提交：`2ede8f6`。
- `v2.0.0` tag 已本地移到 `0f7f2c9`（原指向 `3d92fc1`）。
- 验证：34 个单测通过（1 个 Windows DPAPI 用例在 macOS 跳过），`mac_pet.py --preview --smoke-test` 与 `tests/macos_gui_smoke.py` 通过。

## 待办（需用户确认后执行）

1. 推送分支与 tag（远端直连 GitHub 会超时，需代理 `http://127.0.0.1:7890`）：

   ```sh
   git -c http.proxy=http://127.0.0.1:7890 push origin main macos-menu-bar
   git -c http.proxy=http://127.0.0.1:7890 push --force origin refs/tags/v2.0.0
   ```

2. 调整 v2.0.0 Release 说明：指向合并后的源码（`main`），保留 macOS DMG；Windows 余额条 `APIBalanceTray.exe` 打包后附在同一 Release。
3. v1.0.0 不改代码/tag：只确认 Release 资产与说明只包含 Windows 端桌宠（`APIBalancePet.exe`），不含 macOS 内容。
