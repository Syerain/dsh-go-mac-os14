# Mac 操控：Peekaboo（macOS 14+）

> 产品名：**DSH Go Mac**。

## 结论

Mac 操控的执行层直接使用 [Peekaboo](https://github.com/openclaw/Peekaboo)，不自研 AX/CGEvent
控制层。Peekaboo 以 CLI + MCP 的形式随 App 分发：

- **macOS 15+**：设置里可以开启 Mac 操控；引擎启动时注册 `peekaboo mcp serve`，使用 4.9.8（完整工具集、daemon、远程桥）。
- **macOS 14**：同样可以开启；使用 **3.0.0-beta1 兼容包**，后台安全工具集更小（见下）。
- **macOS 12–13**：页面显示「未就绪」，不启动 helper，也不注册 MCP——兼容包的二进制本身要求 macOS 14。

这样做的原因：Peekaboo 是 MIT 许可、Swift 原生、已有成熟的截图/Accessibility/点击/输入/窗口/菜单
能力；自研等价层需要维护大量 AX 细节和后台输入边界。代价是 Peekaboo 4.x 的 CLI 目标从
`v3.0.0` 起声明 `.macOS(.v15)`，官方发布包无法在 Sonoma 上加载，所以 macOS 14 需要单独固定一个
仍声明 `.macOS(.v14)` 的版本。

## 为什么是 3.0.0-beta1

Peekaboo 每个 tag 的 `Apps/CLI/Package.swift` 声明了 CLI 的最低系统版本：

| tag | CLI 声明 | 二进制 `LC_BUILD_VERSION minos` |
| :--- | :--- | :--- |
| `v3.0.0-beta1`（2025-11-25） | `.macOS(.v14)` | **14.0** |
| `v3.0.0` 及以后（含 4.9.8） | `.macOS(.v15)` | 15.0 |

`minos` 是 dyld 的硬门槛，即使去掉 Swift 侧的版本判断也不会让 4.9.8 在 14 上跑起来。
`3.0.0-beta1` 是最后一个 CLI 仍以 macOS 14 为部署目标、且带新版 MCP 工具面的发布版；它的
二进制只依赖系统库（不需要 `libswiftCompatibilitySpan.dylib`），在 Sonoma 上可直接加载。

## 架构

```
DSH 引擎（bundled runtime）
  └─ @deepseek-ai/dsh-mcp-client（stdio）
       └─ Peekaboo helper: peekaboo mcp serve
            └─ Screen Recording + Accessibility + Event Synthesizing
```

- 不经过自建 HTTP relay；工具直接来自 Peekaboo，模型侧名字是 `mcp__peekaboo__*`。
- 两版 helper 以目录形式随 `.app` 分发（不进入 Flutter assets，避免 Android APK 也跟着变大）：
  - `app/macos/Resources/peekaboo/` → macOS 15+，4.9.8（含 `libswiftCompatibilitySpan.dylib`）
  - `app/macos/Resources/peekaboo-legacy/` → macOS 14，3.0.0-beta1
- 首次在设置页开启时，Swift 按当前系统版本把对应的一版复制到
  `~/Library/Application Support/io.github.billwgong.dshgomac/peekaboo/`（同一目录，系统升级后
  再次开启或重启 App 会替换成另一版），保留 Peekaboo 自己的签名；helper 由 App 启动，macOS 的
  TCC 提示显示为 **dsh_go / DSH Go Mac**，权限也记在它名下。
- `mac-peekaboo.json`（0600）记录是否开启。`macLaunchOverlay` 只有在 macOS 14+、已开启且 helper
  存在时才插入 MCP entry。

## 工具集

### macOS 15+（Peekaboo 4.9.8）

- 允许：`see`、`app`、`window`、`menu`、`click`、`type`、`set_value`、`action`、`scroll`、`press`、
  `verify_state`、`sleep`。
- 禁用：`shell`、`browser`、`agent`、`dialog_*`、`capture`、`paste`、`clipboard`。
- 只暴露后台安全工具；不传 `--allow-foreground`。

### macOS 14（Peekaboo 3.0.0-beta1）

3.0.0-beta1 的工具面还没合并成 4.9.8 的形式：没有 `set_value` / `action` / `press` /
`verify_state`，按键是 `hotkey`。允许清单按等价能力映射：

- 允许：`see`、`app`、`window`、`menu`、`click`、`type`、`scroll`、`hotkey`、`sleep`。
- 禁用：`shell`、`browser`、`agent`、`dialog`、`capture`、`clipboard`、`paste`、`analyze`、`image`、
  `list`、`permissions`、`dock`、`space`、`drag`、`move`、`swipe`。

因此 macOS 14 上少了三件事：AX 属性直写（`set_value`）、通用 AX 动作（`action`）、状态复核
（`verify_state`）。其余后台操控（截屏、读元素、点击、输入、滚动、窗口、菜单、快捷键）可用。

## 设置行为

设置 → Mac 操控（macOS 14+）：

- 开关：写配置后重启本机引擎，让 MCP entry 挂载/移除。
- 权限：Screen Recording、Accessibility；macOS 15+ 另有 Event Synthesizing。按钮会调用
  `peekaboo permissions request ...`（4.9.8），或由 App 直接触发系统 TCC 提示（14 兼容包），
  然后打开对应系统设置页。
  - macOS 14 没有独立的 Event Synthesizing 权限项，合成事件由 Accessibility 覆盖，页面不显示该行。
- 显示 Peekaboo 版本和 helper 状态；macOS 14 会额外显示「兼容包」说明。
- 直接使用 Peekaboo 不提供 DSH 的逐次点击确认；页面明确写「不逐次确认」，并说明权限授予
  DSH Go Mac（dsh_go）。

### macOS 12–13

`dsh/mac_peekaboo` 的 `status` 返回 `supported=false`，页面显示现有的
「这个版本里，Mac 操控模块还没有就绪」。不执行 helper、不请求权限、不注册 MCP。

## 打包与升级

- 固定两版 Peekaboo，`tooling/fetch-peekaboo.sh` 下载并校验各自的固定 SHA：
  - 4.9.8，`peekaboo-macos-arm64.tar.gz`
  - 3.0.0-beta1，`peekaboo-macos-universal.tar.gz`（上游只发 universal；App 原样分发，
    不改签名，代价是 `.app` 多约 17 MB）
- 当前仓库已带两版 binary 与各自的 LICENSE、VERSION；`tooling/build-macos.sh` 把它们复制到
  `.app/Contents/Resources/{peekaboo,peekaboo-legacy}/`，并用 `vtool` 检查
  `LC_BUILD_VERSION minos`：4.9.8 必须是 15.x，兼容包必须是 14.x，防止装错。
- 升级 Peekaboo 时更新脚本里的版本和 SHA，重新生成资源，并在 macOS 15+ 与 macOS 14 实机上分别
  验证权限和 `mcp__peekaboo__*` 工具。4.x 的新版本只能在 15+ 上替换；macOS 14 兼容包在
  Peekaboo 重新提供 `.macOS(.v14)` 构建前不要升级。
- 许可：MIT，Copyright (c) 2025 Peter Steinberger；两版 LICENSE 文本相同，见
  `THIRD_PARTY_NOTICES.md`。

## 验证

1. macOS 15+：开启设置 → 授权三个权限 → 确认引擎日志里出现 `mcp-peekaboo` 且工具可列。
2. macOS 14：开启设置 → 授权屏幕录制和辅助功能 → 同样确认 MCP 工具可列；`hotkey` 可用，
   `verify_state` / `set_value` 不存在。
3. 模型调用 `mcp__peekaboo__see`、`click`、`type`。
4. 关闭开关 → 引擎重启 → 工具消失；macOS 15+ 上 Peekaboo daemon 停止。
5. App bundle 内两版 helper 与固定版本一致（`vtool` 检查 minos），MIT 声明和 license 页存在。

## 已知限制

- 直接 MCP 是后台模式；不提供逐次确认、悬浮条、动作日志和敏感词审批（这些是 Android 手机操控的
  产品层，不是 Peekaboo 的 MCP 能力）。
- 密码管理器、银行/支付类 App、系统设置/钥匙串等高风险目标不在产品放行范围；需要后续用
  Peekaboo 工具策略或额外代理做更细的白名单。
- helper 升级或重新签名可能导致 macOS 要求重新授权。
- macOS 14 兼容包工具集较小（无 `verify_state` / `set_value` / `action`），也没有 Peekaboo daemon。
- macOS 12–13 没有 Mac 操控。
