# Sup2Srt (macOS)

原生 macOS 蓝光 PGS 图形字幕（`.sup`）批量离线转 `.srt` 字幕工具，针对**中英双语蓝光字幕**做了深度优化。支持 **macOS 11.5 及以上**（Apple Silicon + Intel Universal Binary），全程本地离线运行。

## 核心功能

- **原生界面与 Liquid Glass 适配**：采用 **Apple macOS 26/27 Liquid Glass 设计语言**（原生玻璃工具栏、浮动胶囊控制层、柔和滚动边缘羽化与深浅色自适应），同时向下兼容 **macOS 11.5+** 优雅降级。
- **蓝光 PGS (`.sup`) 原生解析**：支持多对象合成（双语上下分离对象）、多段 ODS 拼接、裁剪区域、RLE 解码、BT.709/BT.601 调色板转换，以及 Palette Only Display Update 调色板复用与多对象 Alpha 混合。
- **批量导入与进度估算**：支持 Finder 双击 `.sup` 打开、拖入单个文件或整个文件夹批量导入，实时显示队列状态、已识别帧数与预计剩余时间（ETA），随时可取消。
- **中英双语深度优化 OCR（本地离线 Apple Vision）**：
  - 深底留白 + 低分辨率 2x 放大预处理，白底黑字高对比度兜底重试。
  - 按视觉行 Y 轴聚类严格保持「中文在上、英文在下」双语换行结构。
  - **英文行独立复核**：在「中英混合」模式下自动检测英文行及夹杂少量误识汉字的英文行，切片触发纯英文 (`en-US`) 二次验证。
  - 自动清洗汉字间多余空格，内置中文字幕停顿空格保护与像素垂直投影空格还原能力，修正英文行误识的全角标点 / 撇号空格 / `|` 误识为 `I` 等问题。
- **三栏对照校对与二次识别**：
  - 左侧：支持复选、搜索、筛选（全部 / 待核对 / 双语 / 已勾选）。
  - 中间：原始 PGS 图形字幕流预览（支持深/浅背景切换），与列表双向联动。
  - 右侧：多行双语编辑框、时间轴微调、单条/批量勾选二次识别（支持 12 种语言选项），内置未保存修改离开保护。
- **Srt 字幕工具箱**：
  - **重排 + 单文件/批量去重**：按时间轴自动排序、修复重叠与过短时长并重编号；支持单文件或批量合并蓝光 PGS 淡入/淡出或特效产生的连续重复字幕并延续时间轴。
  - **双语格式处理**：规范化中英标点、仅保留中文、仅保留英文、对调上下行顺序。
  - 清理空白字幕、整体时间轴偏移、支持工具箱操作撤销。
- **多编码导出与防覆盖**：支持单文件或批量导出为 `UTF-8`、`UTF-8 with BOM`、`GBK / GB18030 (Windows 兼容)`，批量导出自动防同名覆盖（大小写不敏感追加 `(2)`、`(3)`）。

## 本地构建与运行

```bash
# 运行单元测试
swift test

# 打包为原生 macOS .app
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh
open build/Sup2Srt.app
```

## GitHub Actions 自动编译

推送到 `main` 分支或触发 `workflow_dispatch` 时，`.github/workflows/build.yml` 会在 `macos-26` 环境自动运行测试并编译 Universal Binary（Apple Silicon + Intel）打包为 `.zip` 与 `.dmg` 上传至 Artifacts；推送 `v*` 标签时会自动发布 GitHub Release。

> 提示：由于 CI 使用 Ad-hoc 签名，首次在其他 Mac 打开下载的 `.dmg`/`.zip` 若遇 Gatekeeper 拦截，可执行以下命令放行：
>
> ```bash
> xattr -cr /Applications/Sup2Srt.app
> ```
