# manifest.json, permissions and packaging

Plugin API version **1**. These rules are the same ones Refbin's plugin loader (`PluginCatalog`)
and installer (`PluginInstaller`) enforce; `scripts/validate_plugin.py` checks all of them.

## Contents

- [Folder layout](#folder-layout)
- [Fields](#fields)
- [Commands](#commands)
- [Process options](#process-options-engine-b-only)
- [Canvas](#canvas-engine-b-only)
- [Permissions](#permissions)
- [Localized text](#localized-text)
- [Loading and installing rules](#loading-and-installing-rules)

## Folder layout

```
com.example.my-plugin/          any folder name; Refbin identifies plugins by `id`
├── manifest.json               required
├── main.js                     engine A entry (or main.py / an executable for engine B)
├── refbin.d.ts                 optional, editor types for engine A
├── refbin_plugin.py            engine B Python helper, if used
└── canvas/index.html           engine B web UI, if used
```

No build step, no package manager, no `node_modules`.

## Fields

```jsonc
{
  "id": "com.example.my-plugin",     // required, see rules below
  "name": "My Plugin",               // required, localized text
  "version": "1.0.0",                // required, free-form string (use semver)
  "apiVersion": 1,                   // optional; > 1 is refused by this Refbin
  "engine": "javascript",            // required: "javascript" (A) | "process" (B)
  "main": "main.js",                 // required, relative path inside the folder
  "description": "What it does.",    // optional, localized text
  "author": "You",                   // optional
  "homepage": "https://example.com", // optional
  "permissions": ["selection"],      // optional, see Permissions
  "commands": [ … ],                 // optional, see Commands
  "process": { … },                  // engine B only
  "canvas": { … }                    // engine B only
}
```

| Field | Rule |
|---|---|
| `id` | lower-case letters and digits in at least two segments joined by `.` or `-` (regex `^[a-z0-9]+([.-][a-z0-9]+)+$`), at most 100 characters. Use reverse-DNS: `com.yourname.tool`. No `_`, no upper case. |
| `name` | must not be empty in English. |
| `main` | relative, no leading `/` or `~`, no `..` escaping the folder, must exist. Engine A: a `.js` file. Engine B: with `process.interpreter`, any script; without it, an executable file (`chmod +x`). Never a native library. |
| `engine` | only `javascript` or `process`. Anything else (`node`, `electron`, …) is refused. |

## Commands

```jsonc
"commands": [
  {
    "id": "tag-wide",                                  // required, unique within the plugin
    "title": { "en": "Tag Wide Images", "zh-Hans": "标记横图", "zh-Hant": "標記橫圖" },
    "contexts": ["gallery", "menu"],                   // default both
    "batch": true,                                     // progress card with a Stop button
    "minSelection": 1                                  // default: 1 for gallery-only commands, else 0
  }
]
```

- `gallery` puts the command in the gallery's right-click **Plugins** submenu (it receives the
  selection); `menu` puts it in the menu bar's **Plugins** menu.
- Commands also appear in Refbin's ⌘K command palette.
- Use `"batch": true` for anything that loops over items, and report progress with
  `ui.progress`; stop as soon as it returns `cancelled: true`.

## Process options (engine B only)

```jsonc
"process": {
  "interpreter": "/usr/bin/python3",  // omit to execute `main` directly
  "arguments": ["--flag"],            // extra arguments after `main`
  "idleTimeout": 20                   // seconds without activity before Refbin stops the program
}
```

Allowed interpreters, exactly: `/usr/bin/python3`, `/bin/sh`, `/bin/zsh`, `/bin/bash`,
`/usr/bin/swift`, `/usr/bin/ruby`, `/usr/bin/perl`, `/usr/bin/osascript`. Never `node` and never
`/usr/bin/env` (it could start anything). For Go, Rust, compiled Swift and so on, ship the
executable as `main` and omit `interpreter`.

## Canvas (engine B only)

```jsonc
"canvas": { "entry": "canvas/index.html", "width": 760, "height": 540 }
```

`entry` must be an `.html`/`.htm` file inside the folder. A JavaScript (engine A) plugin with
`canvas` or `process` is refused: engine A uses native panels instead. See
[engine-b-process.md](engine-b-process.md#canvas).

## Permissions

| Permission | Unlocks | Shown to the user as |
|---|---|---|
| `selection` | `selection.get`, `items.get`, `items.update` | Selected items |
| `files` | `items.path`, `items.add`, and a `path` field on items | Files |
| `network` | `net.fetch`, `items.add` from http(s) URLs, remote loads in the canvas | Network |
| `cli` | running the plugin as a program; implied by `"engine": "process"` | Run programs |

Always available, no permission: `app.info`, `log`, `folders.list`, `ui.*`, `canvas.*`,
`storage.*`.

The user approves the declared permissions the first time a command runs and can revoke them
in Settings › Plugins. A call that needs a missing permission fails with JSON-RPC error
`-32001`. Declare only what the plugin uses.

## Localized text

`name`, `description` and command `title` take either a string (English) or a dictionary:

```json
{ "en": "Count Selection", "zh-Hans": "统计所选项目", "zh-Hant": "統計所選項目" }
```

Refbin shows the user's language and falls back to `en`, so `en` should always be present.
Messages created at run time should follow `app.info().language` (engine A) or the
`language` in `initialize` (engine B).

## Loading and installing rules

Refbin refuses or skips a plugin when:

- `manifest.json` is missing, is not valid JSON, or fails any rule above;
- `main`, `canvas.entry` or a symlink resolves outside the plugin folder;
- the folder (including unpacked `.zip`) is larger than 256 MB;
- another installed plugin already uses the same `id` (dropping a folder with an existing `id`
  *updates* that plugin).

Project policy, also enforced by the validator: ship no native code at all, i.e. no `.dylib`,
`.so`, `.bundle`, `.framework`, `.node`, `.asar`, `.exe`, `.dll` or `.plugin` files and no
`node_modules`.

Distribute a plugin as a `.zip` of its folder (`ditto -c -k --keepParent my-plugin my-plugin.zip`).
Users install it by dragging it onto Settings › Plugins, or by placing the folder in
`~/Library/Application Support/Refbin/Plugins/`.
