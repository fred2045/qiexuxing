# 截图清单

README 里预留了截图占位符（以 HTML 注释形式，未启用），截图补上后去掉对应注释即可显示。

## 统一规范

- 位置：`docs/screenshots/`
- 命名：与 README 占位符路径一致，见下表。
- 建议：Retina 截图（2x）用 `@2x` 后缀，普通图不加重名；README 里直接引用文件名即可，GitHub 会自动适配。
- 语言：主 README（英文）引用英文界面截图；中文版 README 可引用中文界面截图（路径可另存，如 `overlay.zh.png`，引用时改路径）。

## 需要的截图（3 张）

| 文件名 | 内容 | 备注 |
|---|---|---|
| `docs/screenshots/overlay.png` | 全屏休息遮罩 | 含「莫听穿林打叶声」诗句、大倒计时、进度条、推迟/跳过按钮 |
| `docs/screenshots/menubar.png` | 菜单栏弹窗 | 含品牌条、进度环、中心倒计时、设置/退出按钮 |
| `docs/screenshots/settings.png` | 设置窗口 | 时间 / 空闲判定 / 摩擦 / 时段强制 / 通用 五个分区 |

## 补充步骤

1. 把截图放进 `docs/screenshots/`，按上表命名。
2. 在 README（`README.md`、`docs/README.zh-Hans.md`、`docs/README.zh-Hant.md`）中，找到对应的注释行，去掉注释、保留 markdown 图片语法。
3. 如需中文界面截图，可在中文版 README 中把路径改为 `docs/screenshots/overlay.zh.png` 等。

示例（去掉注释前后）：

```markdown
<!-- 启用前： -->
<!-- ![休息遮罩](docs/screenshots/overlay.png) -->

<!-- 启用后： -->
![休息遮罩](docs/screenshots/overlay.png)
```
