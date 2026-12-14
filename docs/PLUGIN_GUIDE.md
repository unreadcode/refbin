# Refbin Plugin Guide

Refbin plugins add commands to Refbin: tag, rename, rate, call web services, show native
dialogs, or open a small web window. Plugin API version: **1**.

The complete specification lives in the [`refbin-plugin` Agent Skill](../skills/refbin-plugin),
so people and AI assistants read the same, single source:

| Topic | File |
|---|---|
| Overview, workflow, common mistakes | [skills/refbin-plugin/SKILL.md](../skills/refbin-plugin/SKILL.md) |
| `manifest.json`, permissions, interpreters, packaging | [references/manifest.md](../skills/refbin-plugin/references/manifest.md) |
| Host API (both engines), Item, events, errors | [references/host-api.md](../skills/refbin-plugin/references/host-api.md) |
| Engine A: JavaScript + native panel schema | [references/engine-a-javascript.md](../skills/refbin-plugin/references/engine-a-javascript.md) |
| Engine B: programs over JSON-RPC + web canvas | [references/engine-b-process.md](../skills/refbin-plugin/references/engine-b-process.md) |
| TypeScript types for engine A | [references/refbin.d.ts](../skills/refbin-plugin/references/refbin.d.ts) |
| Starter plugins (engine A, engine B with the Python helper) | [assets/](../skills/refbin-plugin/assets) |
| Scaffold and validate scripts | [scripts/](../skills/refbin-plugin/scripts) |

Refbin ships no plugins of its own. One complete plugin per engine, covering the whole host
API, lives in the test fixtures:
[`Packages/RefbinCore/Tests/RefbinCoreTests/Fixtures/Plugins`](../Packages/RefbinCore/Tests/RefbinCoreTests/Fixtures/Plugins).

## The short version

- A plugin is a folder with `manifest.json` and one entry file. No build step, no package
  manager, no Node.js or Electron, no native libraries.
- **Engine A** (`"engine": "javascript"`): JavaScript in JavaScriptCore, calling `refbin.*`;
  native panels described as JSON.
- **Engine B** (`"engine": "process"`): any program that speaks JSON-RPC 2.0 over stdin/stdout,
  one object per line; it may also open a web canvas.
- Permissions (`selection`, `files`, `network`, `cli`) are declared in the manifest and
  approved by the user on first use.

## Development loop

```bash
cd skills/refbin-plugin
python3 scripts/create_plugin.py --engine javascript --id com.example.my-plugin --name "My Plugin" \
  ~/Library/Application\ Support/Refbin/Plugins/my-plugin
# … edit manifest.json and main.js …
python3 scripts/validate_plugin.py ~/Library/Application\ Support/Refbin/Plugins/my-plugin
```

1. In Refbin, open **Settings › Plugins** and turn on **Developer Mode** (bottom of the page):
   - **Reload** (⌘R) rescans plugins and stops running ones, so the next command runs your
     current code;
   - **Console** shows JavaScript `console.*` output, program stderr, and load/start/stop events;
   - **Open Plugins Folder**, plus **Show Log** and the id of each plugin.
2. Run commands from the gallery's right-click **Plugins** submenu, the **Plugins** menu, or ⌘K.
3. A plugin that cannot load is listed under **Could Not Load** with the reason.
4. Install someone else's plugin by dragging its folder or `.zip` onto Settings › Plugins.
   Dropping a plugin whose `id` is already installed updates it; built-in ids cannot be replaced.

## With an AI assistant

Install the skill so your assistant loads it automatically when you ask for a Refbin plugin
(see the README's "Build plugins with an AI assistant" section), or point the assistant at
`skills/refbin-plugin/SKILL.md`. The skill tells it to validate the result with
`scripts/validate_plugin.py` before handing it back.

## Checklist before you share a plugin

- [ ] `validate_plugin.py` reports OK (with `--run` for engine B).
- [ ] The `id` is unique reverse-DNS, and `version` has been bumped.
- [ ] `permissions` lists only what the plugin uses.
- [ ] Commands that loop over items are `"batch": true` and stop when `ui.progress` reports Stop.
- [ ] Text follows the user's language (`en`, `zh-Hans`, `zh-Hant`), including `name`,
      `description` and command titles.
- [ ] Engine B writes only protocol messages to stdout and exits when stdin closes.
- [ ] Shared as a `.zip` of the plugin folder: `ditto -c -k --keepParent my-plugin my-plugin.zip`.
