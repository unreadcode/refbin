<div align="center">

<img src="docs/assets/icon.png" width="128" height="128" alt="Refbin app icon">

# Refbin

**The native Mac library for everything you collect.**<br>
Pure Swift. About 75 MB at idle. On-device AI. Your folders stay where they are.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111111?style=flat-square&logo=apple&logoColor=white)](#install)
[![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-111111?style=flat-square&logo=apple&logoColor=white)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#build-from-source)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-3B3B98?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/unreadcode/Refbin?style=flat-square&label=release&color=3B3B98)](https://github.com/unreadcode/Refbin/releases/latest)
[![GitHub stars](https://img.shields.io/github/stars/unreadcode/Refbin?style=flat-square&logo=github&color=111111)](https://github.com/unreadcode/Refbin/stargazers)

[Why Refbin](#why-refbin) · [Features](#features) · [AI and extensions](#ai-and-extensions) · [Install](#install) · [Build from source](#build-from-source)

**English** | [简体中文](README.zh-Hans.md)

<br>

<img src="docs/assets/demo.gif" width="880" alt="Refbin demo: scrolling a masonry moodboard, filtering by colour, finding a poster by the text in it, switching layouts from the command palette, the Palette Board, and switching to dark mode">

</div>

## Why Refbin

<table>
<tr>
<td align="center" width="33%" valign="top"><h3>100%</h3>Swift, with SwiftUI and AppKit.<br>No Electron, no Node.</td>
<td align="center" width="33%" valign="top"><h3>~75&nbsp;MB</h3>of memory at idle. Image analysis runs in a helper that quits when done.</td>
<td align="center" width="33%" valign="top"><h3>1–5&nbsp;ms</h3>to search the text of 20,000 items. Colour and similarity in ~20&nbsp;ms.</td>
</tr>
<tr>
<td align="center" width="33%" valign="top"><h3>7&nbsp;s</h3>to index 10,000 files, with checksums and thumbnails.</td>
<td align="center" width="33%" valign="top"><h3>2.3&nbsp;s</h3>to import a 3,000-item Eagle library with its tags and notes.</td>
<td align="center" width="33%" valign="top"><h3>0</h3>uploads. Text recognition, similarity and colours stay on your Mac.</td>
</tr>
</table>

<sub>Measured on an Apple M4 Mac with a Release build. Search and import figures come from the scale tests in <code>Packages/RefbinCore</code>.</sub>

## Features

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshot-en-dark.png">
  <img src="docs/assets/screenshot-en-light.png" width="880" alt="Refbin showing a moodboard in a masonry layout, with the inspector open on a poster: its rating, tags, colours and recognised text">
</picture>
</p>

<table>
<tr>
<td width="50%" valign="top">

### Your folders, as they are
Mount any folder and Refbin indexes it in place, without copying or moving a file. Rename or move files in Finder and their tags, ratings and notes follow them.

</td>
<td width="50%" valign="top">

### Four layouts
Masonry, justified rows, grid and list (⌘1–⌘4), with a size slider, Space for Quick Look and a full-size viewer that zooms, rotates, flips and picks colours.

</td>
</tr>
<tr>
<td valign="top">

### Search what's in the picture
Text inside images is recognised and searchable. Find similar images, search by dropping an image on the search field, and filter by colour.

</td>
<td valign="top">

### Duplicates and smart folders
Exact and visual duplicates, grouped for review. Save any combination of colour, tags, rating, format and size as a smart folder that updates itself.

</td>
</tr>
<tr>
<td valign="top">

### Remove backgrounds
Cut out the subject of one image or a hundred, on device. Copy a transparent PNG or save it next to the original.

</td>
<td valign="top">

### Palette Board
See the colours of your selection at a glance and copy them as CSS variables, a Tailwind config, SwiftUI code or an SVG swatch card.

</td>
</tr>
<tr>
<td valign="top">

### ⌘K for everything
Jump to folders, libraries, layouts, colours and commands from the keyboard. Chinese titles also match pinyin.

</td>
<td valign="top">

### Collect from anywhere
Drag from Finder or a browser, paste with ⌘V (the source URL is kept), or drop onto the floating collector (⌃⌥D) from any app.

</td>
</tr>
<tr>
<td valign="top">

### Export without the metadata
PNG, JPG, WebP or HEIC with an estimated output size, and GPS and camera data removed by default.

</td>
<td valign="top">

### Bring your library
Import an Eagle `.library` with its folder tree, tags, ratings, notes and source URLs. The original is only read.

</td>
</tr>
</table>

Works with PNG, JPEG, WebP, GIF, HEIC, AVIF, TIFF, BMP, SVG, PDF, camera RAW, PSD, AI and Sketch, plus MP4, MOV, MP3, WAV, M4A, FLAC, TTF and OTF. In English, Simplified Chinese and Traditional Chinese, in light and dark.

<details>
<summary><b>Keyboard shortcuts</b></summary>

| Shortcut | Action |
| :-- | :-- |
| ⌘K | Command palette |
| ⌘F | Search |
| ⌘1 – ⌘4 | Masonry, justified, grid, list |
| ⌘= / ⌘- | Larger / smaller thumbnails |
| Space | Quick Look |
| ⌘V / ⇧⌘V | Paste into the library |
| ⇧⌘I | Import |
| ⇧⌘O | Mount a folder |
| ⇧⌘T | Edit tags and rating |
| ⌥⌘F | Find similar images |
| ⌥⇧⌘C | Remove background and copy |
| ⌥⌘P | Palette Board |
| ⌥⌘N | New smart folder |
| ⌥⌘R | Batch rename |
| ⇧⌘E | Export |
| ⇧⌘F | Show or hide the filter bar |
| ⌥⌘I | Show or hide the inspector |
| ⇧⌘R | Reveal in Finder |
| ⌘⌫ | Move to Trash |
| ⌘Z · ⌘Y | Undo your last change · show History |
| ⌃⌥D | Floating collector (any app; set in Settings) |

</details>

## AI and extensions

<table>
<tr>
<td width="50%" valign="top">

**RefbinMCP**<br>
A built-in [MCP](https://modelcontextprotocol.io) server. Claude, Cursor, Codex and other assistants can search, import, tag and tidy your library.

</td>
<td width="50%" valign="top">

**Agent Skill**<br>
[`skills/refbin-plugin`](skills/refbin-plugin) teaches an AI assistant to write, scaffold and validate Refbin plugins for you.

</td>
</tr>
<tr>
<td width="50%" valign="top">

**Plugins**<br>
Write them in JavaScript with a native panel, or in any language as a program that speaks JSON-RPC.

</td>
<td width="50%" valign="top">

**Local REST API**<br>
Script your library from anything on your Mac, with a token and local-only access.

</td>
</tr>
</table>

**Connect an assistant in 30 seconds**

1. In Refbin, turn on **Settings › Local API › Enable Local REST API**.
2. In **Settings › MCP**, click **Copy MCP JSON Configuration**.
3. Paste it into your assistant's MCP settings, then ask: *"Find red posters with the word SALE and tag them `campaign`."*

Assistants move things to the trash; permanent deletion always waits for your Touch ID or password in Refbin. Everything an assistant changes (tags, ratings, notes, names, trash) is listed in **Edit › Show History** with the values before and after, and each batch can be undone in one click.

<details>
<summary><b>MCP configuration</b></summary>

```json
{ "mcpServers": { "refbin": { "command": "/Applications/Refbin.app/Contents/Helpers/refbin-mcp" } } }
```

For Claude Code:

```bash
claude mcp add --scope user refbin -- /Applications/Refbin.app/Contents/Helpers/refbin-mcp
```

| Tool | Does |
| :-- | :-- |
| `search_assets` | Keyword, text in image, tags, colour, minimum rating, folder, smart folder, format |
| `find_similar_assets` · `get_asset_info` | Visually similar items · full details and file path |
| `list_folders` · `list_tags` · `list_smart_folders` | Library structure |
| `import_from_path` · `import_from_url` · `create_folder` | Add content |
| `update_asset` · `update_assets` | Tags, rating, note, source URL · the same change to many items, undoable as one step in History |
| `move_to_trash` · `delete_permanently` | Reversible removal · permanent, after you confirm in Refbin |

`refbin-mcp --check` tests the connection.

</details>

<details>
<summary><b>REST API endpoints</b></summary>

The server listens on `127.0.0.1` (port set in Settings › Local API) under `/api/v1/`. Send the token from `~/Library/Application Support/Refbin/LocalAPI/token` as `Authorization: Bearer <token>`.

| Method | Path |
| :-- | :-- |
| GET | `application/info` · `library/info` |
| GET | `item/list` · `item/info` · `item/similar` · `item/thumbnail` |
| POST | `item/addFromURL(s)` · `item/addFromPath(s)` · `item/update` · `item/updateMany` |
| POST | `item/moveToTrash` · `item/deletePermanently` |
| GET | `folder/list` · `tag/list` · `smartFolder/list` |
| POST | `folder/create` · `folder/rename` |

Parameters and examples: [docs/API.md](docs/API.md).

</details>

<details>
<summary><b>Writing plugins</b></summary>

A plugin is a folder with a `manifest.json`. Install one by dragging its folder or `.zip` onto **Settings › Plugins**; Developer Mode adds reload and a console.

- [Plugin guide](docs/PLUGIN_GUIDE.md)
- [Specification, templates and scripts](skills/refbin-plugin)

To let an AI assistant write one, link the skill into its skills folder from your clone of this repository:

```bash
ln -s "$PWD/skills/refbin-plugin" ~/.claude/skills/refbin-plugin
```

</details>

## Install

Requires macOS 14 or later on Apple silicon.

1. Download the latest DMG from [Releases](https://github.com/unreadcode/Refbin/releases/latest).
2. Open it and drag **Refbin** to **Applications**.

Builds that aren't notarized yet are blocked by Gatekeeper on first launch. If macOS says Refbin "can't be opened", run this once:

```bash
xattr -dr com.apple.quarantine /Applications/Refbin.app
```

## Build from source

Requires Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
open Refbin.xcodeproj
```

Run the tests:

```bash
xcodebuild -project Refbin.xcodeproj -scheme Refbin test
cd Packages/RefbinMCP && swift test
```

Build a DMG into `dist/` (set `SIGN_IDENTITY` and `NOTARY_PROFILE` to sign and notarize it):

```bash
./scripts/package_dmg.sh
```

<details>
<summary><b>Project layout</b></summary>

| Path | Contents |
| :-- | :-- |
| `App/`, `UI/` | The app: SwiftUI and AppKit |
| `AnalyzerService/` | Helper process for text recognition, similarity and background removal |
| `Packages/RefbinCore/` | Library, database, search, indexing, plugins and REST API |
| `Packages/RefbinMCP/` | The `refbin-mcp` server |
| `skills/refbin-plugin/` | Plugin specification, templates and tools |
| `scripts/`, `Tools/` | DMG packaging, icon and installer artwork |

</details>

Contributions are welcome. Keep user-facing strings in `String(localized:)` and add English, Simplified Chinese and Traditional Chinese translations.

## License

Refbin is free software under the [GNU General Public License v3.0](LICENSE).
