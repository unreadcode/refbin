<div align="center">

<img src="docs/assets/icon.png" width="128" height="128" alt="Refbin 应用图标">

# Refbin

**为 Mac 打造的原生灵感素材库。**<br>
纯 Swift 编写，空闲内存约 75 MB，端侧 AI 离线运行，文件夹原地挂载、不搬不拷。

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white)](#安装)
[![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-111111?style=flat-square&logo=apple&logoColor=white)](#安装)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#从源码构建)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-3B3B98?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/unreadcode/Refbin?style=flat-square&label=release&color=3B3B98)](https://github.com/unreadcode/Refbin/releases/latest)
[![GitHub stars](https://img.shields.io/github/stars/unreadcode/Refbin?style=flat-square&logo=github&color=111111)](https://github.com/unreadcode/Refbin/stargazers)

[为什么选 Refbin](#为什么选-refbin) · [功能](#功能) · [AI 与扩展](#ai-与扩展) · [安装](#安装) · [从源码构建](#从源码构建)

[English](README.md) | **简体中文**

<br>

<img src="docs/assets/demo.gif" width="880" alt="Refbin 演示：滚动瀑布流灵感板、按颜色筛选、按图中文字找到海报、在命令面板里切换布局、色板看板，以及切换到暗色模式">

</div>

## 为什么选 Refbin

<table>
<tr>
<td align="center" width="33%" valign="top"><h3>100%</h3>Swift 编写，SwiftUI 与 AppKit。<br>不用 Electron，也不用 Node。</td>
<td align="center" width="33%" valign="top"><h3>~75&nbsp;MB</h3>空闲内存。图像分析在辅助进程里运行，用完即退出。</td>
<td align="center" width="33%" valign="top"><h3>1–5&nbsp;ms</h3>在 20,000 项中按文字检索。按颜色、找相似约 20&nbsp;ms。</td>
</tr>
<tr>
<td align="center" width="33%" valign="top"><h3>7&nbsp;秒</h3>索引 10,000 个文件，包含校验和与缩略图。</td>
<td align="center" width="33%" valign="top"><h3>2.3&nbsp;秒</h3>导入 3,000 项的 Eagle 资源库，保留标签与备注。</td>
<td align="center" width="33%" valign="top"><h3>0</h3>上传。文字识别、相似度与颜色分析都在你的 Mac 上完成。</td>
</tr>
</table>

<sub>在 Apple M4 Mac 上用 Release 构建测得。检索与迁移数据来自 <code>Packages/RefbinCore</code> 中的规模测试。</sub>

## 功能

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshot-zh-dark.png">
  <img src="docs/assets/screenshot-zh-light.png" width="880" alt="Refbin 以瀑布流显示一个灵感板，右侧检查器显示所选海报的评分、标签、主色和识别出的文字">
</picture>
</p>

<table>
<tr>
<td width="50%" valign="top">

### 直接管理你的文件夹
挂载任意文件夹，Refbin 原地建立索引，不复制、不移动任何文件。在访达里重命名或移动文件，标签、评分和备注都会跟着走。

</td>
<td width="50%" valign="top">

### 四种布局
瀑布流、自适应等高、网格与列表（⌘1–⌘4），可无级缩放；空格快速查看，大图查看器支持缩放、旋转、翻转和取色。

</td>
</tr>
<tr>
<td valign="top">

### 搜到图里的内容
自动识别图中文字并纳入搜索。可以找相似图片、把图片拖到搜索框以图搜图，也能按颜色筛选。

</td>
<td valign="top">

### 查重与智能文件夹
精确重复与视觉相似分组列出，方便清理。颜色、标签、评分、格式、尺寸可以任意组合，存为自动更新的智能文件夹。

</td>
</tr>
<tr>
<td valign="top">

### 一键抠图
在本机完成主体抠图，单张或成百张都行。可以直接复制透明 PNG，也可以另存到原图旁边。

</td>
<td valign="top">

### 色板看板
一眼看清所选图片的配色，并复制为 CSS 变量、Tailwind 配置、SwiftUI 代码或 SVG 色卡。

</td>
</tr>
<tr>
<td valign="top">

### ⌘K 命令面板
用键盘直达文件夹、资源库、布局、颜色和各种命令，中文标题支持拼音和首字母搜索。

</td>
<td valign="top">

### 随手收集
从访达或浏览器直接拖入；⌘V 粘贴入库并保留来源网址；也可以从任何应用拖到悬浮收集窗（⌃⌥D）。

</td>
</tr>
<tr>
<td valign="top">

### 导出时去掉隐私信息
导出为 PNG、JPG、WebP 或 HEIC，先估算输出体积，默认去除 GPS 与相机信息。

</td>
<td valign="top">

### 带上已有的资源库
导入 Eagle `.library`，保留文件夹结构、标签、评分、备注和来源网址，原库只读不改。

</td>
</tr>
</table>

支持 PNG、JPEG、WebP、GIF、HEIC、AVIF、TIFF、BMP、SVG、PDF、相机 RAW、PSD、AI、Sketch，以及 MP4、MOV、MP3、WAV、M4A、FLAC、TTF 和 OTF。界面提供简体中文、繁体中文和英文，支持浅色与深色外观。

<details>
<summary><b>快捷键</b></summary>

| 快捷键 | 操作 |
| :-- | :-- |
| ⌘K | 命令面板 |
| ⌘F | 搜索 |
| ⌘1 – ⌘4 | 瀑布流、自适应、网格、列表 |
| ⌘= / ⌘- | 放大 / 缩小缩略图 |
| 空格 | 快速查看 |
| ⌘V / ⇧⌘V | 粘贴入库 |
| ⇧⌘I | 导入 |
| ⇧⌘O | 挂载文件夹 |
| ⇧⌘T | 编辑标签和评分 |
| ⌥⌘F | 查找相似图片 |
| ⌥⇧⌘C | 抠图并复制 |
| ⌥⌘P | 色板看板 |
| ⌥⌘N | 新建智能文件夹 |
| ⌥⌘R | 批量重命名 |
| ⇧⌘E | 导出 |
| ⇧⌘F | 显示或隐藏筛选栏 |
| ⌥⌘I | 显示或隐藏检查器 |
| ⇧⌘R | 在访达中显示 |
| ⌘⌫ | 移到废纸篓 |
| ⌘Z · ⌘Y | 撤销你刚才的改动 · 显示操作记录 |
| ⌃⌥D | 悬浮收集窗（任何应用中可用，可在设置里修改） |

</details>

## AI 与扩展

<table>
<tr>
<td width="50%" valign="top">

**RefbinMCP**<br>
内置 [MCP](https://modelcontextprotocol.io) 服务器，Claude、Cursor、Codex 等 AI 助手可以帮你检索、导入、打标签和整理图库。

</td>
<td width="50%" valign="top">

**Agent Skill**<br>
[`skills/refbin-plugin`](skills/refbin-plugin) 教会 AI 助手替你编写、生成和校验 Refbin 插件。

</td>
</tr>
<tr>
<td width="50%" valign="top">

**插件**<br>
用 JavaScript 编写并配原生面板，或用任何语言写一个通过 JSON-RPC 通信的程序。

</td>
<td width="50%" valign="top">

**本地 REST API**<br>
本机任何脚本都能调用，有令牌保护，只接受本机访问。

</td>
</tr>
</table>

**30 秒接入 AI 助手**

1. 在 Refbin 中打开 **设置 › 本地 API › 启用本地 REST API**。
2. 在 **设置 › MCP** 中点 **拷贝 MCP JSON 配置**。
3. 粘贴到 AI 助手的 MCP 设置里，然后说：“找出带有 SALE 字样的红色海报，打上 `campaign` 标签”。

AI 助手只会把文件移到废纸篓；永久删除一律要你在 Refbin 中用触控 ID 或密码确认。AI 改过的标签、评分、备注、文件名和废纸篓状态都会列在「编辑 › 显示操作记录」里，附带改动前后的值，每一批都能一键撤销。

<details>
<summary><b>MCP 配置</b></summary>

```json
{ "mcpServers": { "refbin": { "command": "/Applications/Refbin.app/Contents/Helpers/refbin-mcp" } } }
```

Claude Code：

```bash
claude mcp add --scope user refbin -- /Applications/Refbin.app/Contents/Helpers/refbin-mcp
```

| 工具 | 作用 |
| :-- | :-- |
| `search_assets` | 关键词、图中文字、标签、颜色、最低星级、文件夹、智能文件夹、格式 |
| `find_similar_assets` · `get_asset_info` | 相似图片 · 完整信息与文件路径 |
| `list_folders` · `list_tags` · `list_smart_folders` | 资源库结构 |
| `import_from_path` · `import_from_url` · `create_folder` | 添加内容 |
| `update_asset` · `update_assets` | 标签、评分、备注、来源网址 · 批量做同一处修改，在操作记录里可一步撤销 |
| `move_to_trash` · `delete_permanently` | 可恢复的删除 · 在 Refbin 中确认后永久删除 |

`refbin-mcp --check` 可以检查连接。

</details>

<details>
<summary><b>REST API 端点</b></summary>

服务只监听 `127.0.0.1`（端口在 设置 › 本地 API 中设置），路径前缀为 `/api/v1/`。请求时把 `~/Library/Application Support/Refbin/LocalAPI/token` 中的令牌放在 `Authorization: Bearer <token>` 里。

| 方法 | 路径 |
| :-- | :-- |
| GET | `application/info` · `library/info` |
| GET | `item/list` · `item/info` · `item/similar` · `item/thumbnail` |
| POST | `item/addFromURL(s)` · `item/addFromPath(s)` · `item/update` · `item/updateMany` |
| POST | `item/moveToTrash` · `item/deletePermanently` |
| GET | `folder/list` · `tag/list` · `smartFolder/list` |
| POST | `folder/create` · `folder/rename` |

参数与示例见 [docs/API.md](docs/API.md)（英文）。

</details>

<details>
<summary><b>编写插件</b></summary>

插件是一个含 `manifest.json` 的文件夹。把插件文件夹或 `.zip` 拖到 **设置 › 插件** 即可安装；开启开发者模式后可以一键重新载入并查看控制台。

- [插件指南](docs/PLUGIN_GUIDE.md)（英文）
- [完整规范、模板与脚本](skills/refbin-plugin)

想让 AI 助手帮你写插件，在本仓库的本地副本中把 skill 链接到它的 skills 目录：

```bash
ln -s "$PWD/skills/refbin-plugin" ~/.claude/skills/refbin-plugin
```

</details>

## 安装

需要 macOS 14 或更高版本、Apple 芯片。

1. 从 [Releases](https://github.com/unreadcode/Refbin/releases/latest) 下载最新的 DMG。
2. 打开后把 **Refbin** 拖到 **应用程序**。

尚未公证的版本首次打开时会被门禁（Gatekeeper）拦下。如果 macOS 提示“无法打开 Refbin”，运行一次：

```bash
xattr -dr com.apple.quarantine /Applications/Refbin.app
```

## 从源码构建

需要 Xcode 16 或更高版本与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
brew install xcodegen
xcodegen generate
open Refbin.xcodeproj
```

运行测试：

```bash
xcodebuild -project Refbin.xcodeproj -scheme Refbin test
cd Packages/RefbinMCP && swift test
```

打包 DMG，输出到 `dist/`（设置 `SIGN_IDENTITY` 和 `NOTARY_PROFILE` 即可签名并公证）：

```bash
./scripts/package_dmg.sh
```

<details>
<summary><b>目录结构</b></summary>

| 路径 | 内容 |
| :-- | :-- |
| `App/`、`UI/` | 应用本体：SwiftUI 与 AppKit |
| `AnalyzerService/` | 负责文字识别、相似图和抠图的辅助进程 |
| `Packages/RefbinCore/` | 资源库、数据库、搜索、索引、插件与 REST API |
| `Packages/RefbinMCP/` | `refbin-mcp` 服务器 |
| `skills/refbin-plugin/` | 插件规范、模板与工具 |
| `scripts/`、`Tools/` | DMG 打包、图标与安装界面素材 |

</details>

欢迎贡献。界面文字请用 `String(localized:)`，并补齐英文、简体中文和繁体中文翻译。

## 许可

Refbin 是自由软件，以 [GNU 通用公共许可证第 3 版](LICENSE)（GPL-3.0）发布。
