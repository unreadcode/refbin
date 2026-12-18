# 更新日志 · Changelog

Refbin 的所有重要变更都记录在这个文件里。每个版本先写中文，再写英文，两种语言都会出现在
GitHub Release 和 Refbin 的更新窗口里。

All notable changes to Refbin are documented in this file, in Simplified Chinese and English.
Each version lists the Chinese notes first, then the English ones; both appear in the GitHub
Release and in Refbin's update window.

格式基于 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循[语义化版本](https://semver.org/lang/zh-CN/)。

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.2.0] - 2026-12-18

上万个文件夹也能流畅浏览；每个资源库可以分别决定分析哪些内容，随时暂停。

### 新增

- 侧边栏可以按名称筛选文件夹，匹配的文件夹连同上级一起显示。
- 设置新增「分析」页（资源库切换菜单里也有）：每个资源库单独设置图内文字识别（关闭、快速、精准）、
  以图搜图与视觉查重、主色调。关掉某项立即停止，已有结果保留；重新开启后只补齐还没做过的图片。
- 左下角进度旁边新增暂停按钮：暂停后不再索引和分析，CPU 和磁盘读写马上停下来。
- 文件夹和图片的右键菜单新增「立即分析」：只建了基础索引或已暂停时也能用，排在最前面。
- 正在浏览的文件夹优先分析。

### 改进

- 大资源库的门槛从 5 万张降到 1 万张；只建了基础索引时，左下角可以一键分析全部图片。

### 修复

- 有上万个文件夹时，侧边栏让界面持续卡顿：切换文件夹慢、画廊滚不动、缩略图迟迟不出来。
- 大照片（JPEG、PNG、HEIC）的缩略图一张一张慢慢出来。现在只有会整张读入内存的格式（TIFF、PSD 等）
  才逐张处理。

---

Folder trees with tens of thousands of folders browse smoothly, and each library chooses what it
analyses and can pause at any time.

### Added

- Filter the sidebar's folders by name; matches are shown with the folders above them.
- Settings › Analysis, also in the library menu, sets for each library: text in images (off, fast
  or accurate), similar images and visual duplicates, and dominant colours. Turning one off stops
  it at once and keeps what was found; turning it back on only fills in the images without it.
- A pause button beside the progress at the bottom left stops indexing and analysis, so the CPU
  and disk go quiet straight away.
- Analyze Now in the folder and image menus runs first, even with a basic index or while paused.
- The folder you are browsing is analysed before the others.

### Changed

- Libraries of 10 000 images or more (was 50 000) start with a basic index, and the bottom left
  offers to analyse every image.

### Fixed

- With tens of thousands of folders the sidebar kept the window busy: switching folders lagged,
  the gallery would not scroll and thumbnails were slow to appear.
- Thumbnails of large photos (JPEG, PNG, HEIC) appeared one by one. Only formats read whole into
  memory, such as TIFF and PSD, are still processed one at a time.

## [1.1.1] - 2026-12-18

大库和外接盘不再卡死：十几万张图的 U 盘也能流畅浏览，占用的空间也小得多。

### 修复

- 挂载十几万张图的文件夹（尤其是 U 盘等外接盘）时，内存会涨到好几 GB、CPU 长时间满载、界面卡住。
  现在 15 万张图约 1 分钟建完索引，界面保持流畅。
- 索引途中拔出外接盘，不再把盘上的文件标成读取失败或从库里移除；重新插上后自动继续。
- 没有读取权限的文件夹（包括 App 没有权限访问的外接盘）不再被当成文件已删除，标签都会保留。
- 超大的未压缩图片（TIFF、PSD 等）逐张处理，不会同时占用大量内存。

### 新增

- 设置 › 存储空间：查看缩略图缓存占用，设置上限（默认 2 GB），一键清理。缓存满了时，最久没显示
  过的缩略图会被先删除。
- 大资源库（5 万张以上）和外接盘默认只建基础索引：文件名、尺寸、格式、精确查重，不做文字识别、
  颜色和相似度分析。要搜索哪些文件夹，在侧边栏右键开启分析即可，子文件夹一起分析；也可以在设置里
  改成分析所有图片。
- 文件 › 重新扫描资源库，用于网络盘等其他电脑改动过的文件夹。

---

Big libraries and external drives no longer bog Refbin down: a USB drive with a hundred thousand
images browses smoothly and takes far less disk space.

### Fixed

- Mounting a folder with a hundred thousand or more images, especially on a USB or other external
  drive, could take memory to several gigabytes, keep the CPU busy for a long time and freeze the
  window. 150 000 images are now indexed in about a minute and the window stays responsive.
- Unplugging an external drive while it is being indexed no longer marks its files as unreadable
  or removes them from the library; indexing resumes when the drive is back.
- Folders Refbin may not read, including an external drive it has no permission for, no longer
  count as deleted, so their tags are kept.
- Very large uncompressed images (TIFF, PSD and the like) are processed one at a time instead of
  taking a lot of memory together.

### Added

- Settings › Storage shows how much space thumbnails take, sets a limit (2 GB by default) and
  clears them. When the cache is full, the thumbnails shown least recently go first.
- Big libraries (50 000 images or more) and external drives start with a basic index: names,
  sizes, formats and exact duplicates, without text recognition, colours or similar-image search.
  Right-click a folder in the sidebar to analyse it and its subfolders, or analyse every image in
  Settings.
- File › Rescan Library, for network shares and other folders changed from another computer.

## [1.1.0] - 2026-12-17

让 AI 助手放心整理素材：谁改了什么都有记录，改错了一键撤销。

### 新增

- 操作记录（编辑 › 显示操作记录，⌘Y）：对标签、评分、备注、来源网址、文件名和废纸篓的每一次
  改动都会记下改动前后的值，并注明是谁做的：你自己、插件、AI 助手（显示 Claude、Cursor 等客户端
  名称）还是其他 App。可以按来源筛选，逐张查看改了哪些标签、评分从几星变成几星。
- 整批撤销：任何一批改动都可以一键撤销。撤销之后又被改过的图片保持不变，不会覆盖你后来的修改；
  撤销本身也能再撤销。重命名标签和删除标签同样可以撤销。
- ⌘Z 撤销你在主窗口里的上一次改动。

### AI 与扩展

- MCP 新工具 `update_assets`：一次给最多 500 个项目做同样的修改，在操作记录里只算一条，便于
  检查和撤销。本地 REST API 对应新增 `item/updateMany`。

操作记录保留 90 天。

---

Let AI assistants tidy your library with confidence: every change is recorded with who made it,
and a wrong batch is undone in one click.

### Added

- History (Edit › Show History, ⌘Y): every change to tags, ratings, notes, source URLs, file
  names and the trash is recorded with its values before and after, and with who made it: you,
  a plugin, an AI assistant (named after its client, such as Claude or Cursor) or another app.
  Filter by source and see, item by item, which tags were added or removed and how ratings
  changed.
- Undo a whole batch in one click. Items changed again since are left as they are, so your
  later edits are never overwritten, and an undo can itself be undone. Renaming and deleting
  tags can be undone too.
- ⌘Z undoes your last change in the main window.

### AI and extensions

- New MCP tool `update_assets` makes the same change to up to 500 items as one History entry,
  easy to review and undo. The Local REST API gains `item/updateMany`.

History is kept for 90 days.

## [1.0.0] - 2026-12-14

Refbin 的第一个公开版本：一个原生的 Mac 素材库，用来收集图片、视频、字体等各种参考资料。
需要 macOS 14 或更高版本，适用于 Apple 芯片的 Mac。

### 新增

#### 资源库
- 挂载任意文件夹，原地浏览，不复制也不移动文件。在访达里重命名或移动文件后，标签、评分和备注
  会跟着文件走，即使当时 Refbin 没有运行。
- 托管资源库：文件复制到一个可随身携带的文件夹里统一管理。
- 导入 Eagle `.library`，保留文件夹结构、标签、评分、备注和来源网址。原资源库只读不写。
- 废纸篓（可恢复）、重复项检查（完全相同和视觉相似），以及可保存颜色、标签、评分、格式、
  尺寸任意组合的智能文件夹。

#### 浏览
- 四种布局：瀑布流、等高行、网格和列表（⌘1–⌘4），缩略图大小可调。
- 空格键快速查看；全尺寸查看器支持缩放、旋转、翻转和取色。
- 检查器：评分、标签、备注、来源网址、主色和识别出的文字。
- 透明图片显示棋盘格底；支持浅色和深色外观。

#### 搜索
- 在本机识别图片里的文字并可搜索，支持中文和英文。
- 查找相似图片；把图片拖到搜索框即可以图搜图；按颜色、标签、评分、格式、备注和来源筛选。
- ⌘K 命令面板，可跳转文件夹、资源库、布局、颜色和命令。中文标题支持拼音匹配。

#### 收集与导出
- 从访达或浏览器拖入；⌘V 粘贴（保留来源网址）；或在任意 App 里拖到悬浮收集框（⌃⌥D）。
- 在本机抠图，一张或一百张都行。可拷贝透明 PNG，或存到原图旁边。
- 色板看板：把所选素材的颜色拷贝为 CSS 变量、Tailwind 配置、SwiftUI 代码或 SVG 色卡。
- 导出为 PNG、JPG、WebP 或 HEIC，并预估文件大小。默认移除 GPS 和相机信息。支持批量重命名
  和批量打标签。

#### AI 与扩展
- 内置 MCP 服务器 RefbinMCP：Claude、Cursor、Codex 等助手可以搜索、导入、打标签和整理资源库。
  允许移到废纸篓；永久删除必须在 Refbin 里通过触控 ID 或密码确认。
- Agent Skill（`skills/refbin-plugin`）：教助手编写并校验插件。
- 插件可用 JavaScript 编写并带原生面板，也可以用任何语言通过 JSON-RPC 编写。
- 本地 REST API，只监听 `127.0.0.1`，由令牌保护。

#### App
- 通过“Refbin › 检查更新…”手动检查更新，或在“设置 › 通用”里开启自动检查。更新从 GitHub
  Releases 下载，校验 SHA-256 和代码签名后原地安装。
- 支持英文、简体中文和繁体中文。

### 性能

在 Apple M4 Mac 上用 Release 构建实测：

- 空闲时内存约 75 MB。图像分析在辅助进程里进行，完成后自动退出。
- 两万项文字检索 1–5 毫秒；按颜色和相似度查询约 20 毫秒。
- 索引一万个文件（含校验和与缩略图）约 7 秒。

---

The first public release of Refbin, a native Mac library for the images, videos, fonts and
other references you collect. Requires macOS 14 or later on Apple silicon.

### Added

#### Libraries
- Mount any folder and browse it in place: nothing is copied or moved. Tags, ratings and
  notes follow files that are renamed or moved in Finder, even while Refbin is closed.
- Managed libraries that keep their own copies in a portable folder.
- Import an Eagle `.library` with its folder tree, tags, ratings, notes and source URLs.
  The original library is only read.
- Trash with restore, duplicates review (exact and visual) and smart folders that save any
  combination of colour, tags, rating, format and size.

#### Browsing
- Four layouts: masonry, justified rows, grid and list (⌘1–⌘4), with a thumbnail size slider.
- Quick Look with Space and a full-size viewer that zooms, rotates, flips and picks colours.
- Inspector with rating, tags, notes, source URL, dominant colours and recognised text.
- A checkerboard behind transparent images, and light and dark appearance.

#### Search
- Text inside images is recognised on device and searchable, in English and Chinese.
- Find similar images, search by dropping an image on the search field, and filter by colour,
  tags, rating, format, notes and source.
- ⌘K command palette for folders, libraries, layouts, colours and commands. Chinese titles
  also match pinyin.

#### Collecting and exporting
- Drag from Finder or a browser, paste with ⌘V (the source URL is kept), or drop onto the
  floating collector (⌃⌥D) from any app.
- Remove the background of one image or a hundred, on device. Copy a transparent PNG or save it
  next to the original.
- Palette Board: the colours of a selection, copied as CSS variables, a Tailwind config,
  SwiftUI code or an SVG swatch card.
- Export to PNG, JPG, WebP or HEIC with an estimated size. GPS and camera data are removed by
  default. Batch rename and batch tagging.

#### AI and extensions
- RefbinMCP, a built-in MCP server: Claude, Cursor, Codex and other assistants can search,
  import, tag and tidy the library. Moving to the trash is allowed; permanent deletion always
  waits for Touch ID or your password in Refbin.
- Agent Skill (`skills/refbin-plugin`) that teaches an assistant to write and validate plugins.
- Plugins in JavaScript with a native panel, or in any language over JSON-RPC.
- Local REST API on `127.0.0.1`, protected by a token.

#### App
- Check for updates from Refbin › Check for Updates… or automatically (Settings › General).
  Updates are downloaded from GitHub Releases, verified against their SHA-256 checksum and
  signature, and installed in place.
- English, Simplified Chinese and Traditional Chinese.

### Performance

Measured on an Apple M4 Mac with a Release build:

- About 75 MB of memory at idle. Image analysis runs in a helper that quits when it is done.
- 1–5 ms to search the text of 20,000 items; colour and similarity queries in about 20 ms.
- 7 s to index 10,000 files, including checksums and thumbnails.

[Unreleased]: https://github.com/unreadcode/Refbin/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/unreadcode/Refbin/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/unreadcode/Refbin/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/unreadcode/Refbin/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/unreadcode/Refbin/releases/tag/v1.0.0
