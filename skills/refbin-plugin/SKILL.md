---
name: refbin-plugin
description: Create, modify, debug and validate plugins for Refbin, the native macOS image reference manager. Use when the user wants to build or fix a Refbin plugin or extension, write a manifest.json for Refbin, automate tagging/renaming/rating of items in a Refbin library with a script, add a command to Refbin's Plugins menu, show a native panel or a web canvas in Refbin, or mentions refbin.d.ts, refbin_plugin.py, engine "javascript" or engine "process".
license: GPL-3.0-only
metadata:
  plugin-api-version: "1"
---

# Refbin plugins

A Refbin plugin is **a folder with a `manifest.json`** and one entry file. There is no build
step and no package manager. Two engines exist, nothing else:

| | Engine A: `"engine": "javascript"` | Engine B: `"engine": "process"` |
|---|---|---|
| Runs | JavaScriptCore inside Refbin, own thread | a separate program (Python, shell, compiled binary…) |
| Talks via | `refbin.*` async functions | JSON-RPC 2.0, one JSON object per line on stdin/stdout |
| UI | native panels (`ui.showPanel`, JSON → SwiftUI) | native panels **and** an optional web canvas (WKWebView) |
| Good for | tagging, rating, renaming, web APIs, quick dialogs | heavy processing, local files, libraries, rich web UI |
| Start from | `assets/hello-js/` | `assets/hello-python/` (with `refbin_plugin.py`) |

Never use Node.js, Electron, npm packages, `require`, native libraries (`.dylib`, `.so`, `.node`…),
or `/usr/bin/env` as an interpreter: Refbin refuses them.

## Workflow

Copy this checklist and tick it off:

```
- [ ] 1. Pick the engine (table above). Default to engine A unless B is needed.
- [ ] 2. Scaffold with scripts/create_plugin.py
- [ ] 3. Write manifest.json: id, name, commands, minimal permissions
- [ ] 4. Implement each command
- [ ] 5. Run scripts/validate_plugin.py until it reports 0 errors (and fix warnings)
- [ ] 6. Tell the user how to install, reload and test it
```

### 1–2. Scaffold

Run from this skill's directory (paths below are relative to it):

```bash
python3 scripts/create_plugin.py --engine javascript --id com.example.my-plugin \
  --name "My Plugin" --name-zh-hans "我的插件" --name-zh-hant "我的外掛" <dest-folder>
# engine B: --engine python
```

`<dest-folder>`: the user's project folder, or directly
`~/Library/Application Support/Refbin/Plugins/<folder>` so Refbin can load it while developing.

### 3. Manifest essentials

```json
{
  "id": "com.example.my-plugin",
  "name": { "en": "My Plugin", "zh-Hans": "我的插件", "zh-Hant": "我的外掛" },
  "version": "0.1.0",
  "apiVersion": 1,
  "engine": "javascript",
  "main": "main.js",
  "permissions": ["selection"],
  "commands": [
    { "id": "tag-wide", "title": { "en": "Tag Wide Images", "zh-Hans": "标记横图", "zh-Hant": "標記橫圖" }, "batch": true }
  ]
}
```

- `id`: lower-case reverse-DNS, `.` or `-` between segments, no `_`.
- `permissions`: only what the code calls. `selection` → `selection.get`, `items.get`,
  `items.update`; `files` → `items.path`, `items.add`; `network` → `net.fetch`; `cli` → engine B
  (implied).
- Commands: `contexts` `["gallery"]` (right-click, gets the selection) and/or `["menu"]`
  (menu bar); `"batch": true` for loops over items.
- Engine B adds `"process": { "interpreter": "/usr/bin/python3" }` and optionally
  `"canvas": { "entry": "canvas/index.html" }`.
- Full rules: [references/manifest.md](references/manifest.md).

### 4. Implement

Engine A (`main.js`): register one handler per manifest command.

```js
/// <reference path="refbin.d.ts" />
refbin.commands.register('tag-wide', async ({ selection }) => {
  const items = await refbin.items.get(selection);
  for (let i = 0; i < items.length; i++) {
    if (await refbin.ui.progress(i, items.length)) break;         // user pressed Stop
    const item = items[i];
    if ((item.width ?? 0) > (item.height ?? 0)) await refbin.items.update(item.id, { addTags: ['wide'] });
  }
});
```

Engine B (`main.py` + `refbin_plugin.py` copied next to it):

```python
from refbin_plugin import Plugin, log

plugin = Plugin()

@plugin.command("tag-wide")
def tag_wide(context):
    items = plugin.selection()
    for done, item in enumerate(items):
        if plugin.progress(done, len(items)):
            break
        if item.get("width", 0) > item.get("height", 0):
            plugin.call("items.update", {"ids": [item["id"]], "addTags": ["wide"]})

plugin.run()
```

Rules that apply to both:

- Ids are strings; an item looks like `{id, name, ext, size, width, height, tags, folders,
  star, annotation, url, palettes, …}`. Check fields that may be missing (`width`, `star`).
- Batch work: call `ui.progress(done, total)` and stop when it reports cancellation.
- User-facing text follows the user's language: `(await refbin.app.info()).language` /
  `plugin.language` (`en`, `zh-Hans`, `zh-Hant`; fall back to `en`).
- Ask for input with a panel (`ui.showPanel`), not by guessing.
- Engine A has no `fetch`, DOM, `require` or file access: use `refbin.net.fetch`, panels,
  `refbin.items.*`, `refbin.storage`.
- Engine B: **stdout is for protocol messages only**; log to stderr (the helper redirects
  `print` for you). Exit when stdin closes. Use the standard library only; `/usr/bin/python3`
  may be 3.9.

Load the reference you need, no more:

| Need | Read |
|---|---|
| Every host method, the Item shape, events, error codes | [references/host-api.md](references/host-api.md) |
| Engine A runtime, panel schema (all node types), patterns, TypeScript | [references/engine-a-javascript.md](references/engine-a-javascript.md) |
| Engine B protocol, lifecycle, environment, Python helper, canvas | [references/engine-b-process.md](references/engine-b-process.md) |
| Manifest fields, permissions, interpreters, packaging rules | [references/manifest.md](references/manifest.md) |
| Exact JavaScript API types | [references/refbin.d.ts](references/refbin.d.ts) |

### 5. Validate (always)

```bash
python3 scripts/validate_plugin.py <plugin-folder>          # manifest, paths, safety, syntax, permissions
python3 scripts/validate_plugin.py <plugin-folder> --run    # engine B: also starts it and checks the handshake
```

Fix every `ERROR`, then the `WARNING`s; `NOTE`s are advice. Re-run until it prints `OK`. The
validator checks the same rules as Refbin's loader plus the safety policy (no symlinks leaving
the folder, no native code, no `node_modules`, ≤ 256 MB), compiles the code (JavaScriptCore for
engine A, the system Python for engine B), and compares declared permissions with calls.

### 6. Install and test (tell the user)

1. Install: drag the folder (or a `.zip` of it) onto **Refbin › Settings › Plugins**, or keep it
   in `~/Library/Application Support/Refbin/Plugins/`.
2. Turn on **Developer Mode** at the bottom of Settings › Plugins. **Reload** (⌘R) picks up code
   changes; **Console** shows `console.log` (engine A) and stderr (engine B).
3. Run the command from the gallery's right-click **Plugins** submenu, the **Plugins** menu, or
   ⌘K. Approve the permission prompt on first run.
4. Load errors appear under **Could Not Load** in Settings › Plugins.
5. Share: `ditto -c -k --keepParent <folder> <name>.zip`. Bump `version` for updates; dropping a
   plugin with the same `id` updates it.

## Common mistakes

| Symptom | Fix |
|---|---|
| Plugin missing, "identifier must look like…" | `id` lower-case, `.`/`-` only, ≥ 2 segments |
| Command does nothing (engine A) | `commands.register` id must equal the manifest command id |
| "permission" error `-32001` | add the permission the call needs to `permissions` |
| Engine B hangs or "invalid JSON" | something printed to stdout; log to stderr |
| Engine B never stops | exit when stdin reaches EOF (the helper's `plugin.run()` does) |
| `canvas` refused | canvas is engine B only; engine A uses `ui.showPanel` |
| `ModuleNotFoundError` | no third-party packages; vendor pure-Python code into the folder or use the standard library |
