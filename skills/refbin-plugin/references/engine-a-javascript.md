# Engine A: JavaScript in JavaScriptCore + native panels

`"engine": "javascript"`, `"main": "main.js"`. Types: [refbin.d.ts](refbin.d.ts).
Choose engine A for anything that only needs the host API: tagging, renaming, sorting, rating,
calling a web API with `net.fetch`, asking the user with a panel.

## Contents

- [Runtime](#runtime)
- [Commands](#commands)
- [Panels (declarative native UI)](#panels-declarative-native-ui)
- [Patterns](#patterns)
- [TypeScript](#typescript)

## Runtime

- JavaScriptCore, ES2020+ with `async`/`await` and Promises, on its own thread (a slow script
  never blocks Refbin's UI).
- Globals: `refbin`, `console` (`log`, `info`, `debug`, `warn`, `error`), `setTimeout`,
  `clearTimeout`. **Nothing else**: no `require`, `import`, `fetch`, `XMLHttpRequest`,
  `Buffer`, DOM, `process`, timers beyond `setTimeout`, or file access. Use `refbin.net.fetch`
  and `refbin.items.*`.
- The script runs top to bottom once when one of the plugin's commands first runs; register
  handlers at the top level.
- The context is released after 2 minutes idle (never while a panel is open). Keep anything
  that must survive in `refbin.storage`.
- A thrown error or rejected promise from a command is shown to the user and logged with its
  line number in the plugin console.
- `console.*` goes to Settings › Plugins › Console (Developer Mode).

## Commands

```js
/// <reference path="refbin.d.ts" />
refbin.commands.register('tag-wide', async ({ selection }) => {
  const items = await refbin.items.get(selection);
  let done = 0;
  for (const item of items) {
    if (await refbin.ui.progress(done++, items.length)) break;   // user pressed Stop
    if ((item.width ?? 0) > (item.height ?? 0)) {
      await refbin.items.update(item.id, { addTags: ['wide'] });
    }
  }
  return { done };
});
```

- Every `commands[].id` in the manifest needs a `register` call with the same id.
- The handler receives `{ command, selection }` (selected item ids, possibly empty for menu
  commands). Its return value (any JSON) is the command's result.
- Prefer one `items.update(ids, …)` with many ids over a call per item when the change is the
  same for all of them.

## Panels (declarative native UI)

`refbin.ui.showPanel(schema, onAction)` renders a JSON tree as a native SwiftUI sheet and
resolves to the panel id. Engine B can show the same panels with the `ui.showPanel` method.

```ts
interface PanelSchema { id?: string; title: string; width?: number; children: UINode[] }
```

| `type` | Keys |
|---|---|
| `text` | `text`, `style`: `body` \| `headline` \| `caption` \| `secondary` \| `monospaced` |
| `textField`, `textArea` | `id`, `label`, `placeholder`, `value` |
| `toggle` | `id`, `label`, `value` (bool) |
| `picker`, `segmented` | `id`, `label`, `value`, `options`: `["a", "b"]` or `[{ "value", "label" }]` |
| `slider` | `id`, `label`, `min`, `max`, `step`, `value` |
| `list` | `id`, `items`: `[{ id?, title, subtitle?, asset?: itemId, symbol?: SF Symbol }]`, `selectable`, `height` |
| `button` | `id`, `title`, `role`: `normal` \| `primary` \| `cancel` \| `destructive`, `disabled` |
| `progress` | `value` 0–1 (omit for a spinner), `label` |
| `image` | `symbol` (SF Symbol name) |
| `divider` | – |
| `group`, `row` | `label`, `children` |
| `section` | `title`, `children` |
| `buttons` | `children` (buttons); as the **last** node it becomes the footer |

Behaviour:

- A button with `role: "cancel"` closes the panel (and fires `ui.closed`). Any other button
  calls `onAction(action, values, payload)` where `action` is the button id and `values` holds
  every input's current value keyed by its `id`. A selectable list's value is an array of
  selected row ids. `payload.panel` is the panel id.
- The panel stays open until you call `refbin.ui.closePanel(id)` or the user cancels.
- `showPanel` (or `updatePanel`) with the same `id` replaces the open panel: use it for live
  validation or progress.
- A list row with `asset` shows that item's thumbnail.

```js
refbin.commands.register('rename-tag', async () => {
  await refbin.ui.showPanel({
    id: 'rename',
    title: 'Rename Tag',
    children: [
      { type: 'textField', id: 'name', label: 'New name', placeholder: 'e.g. Hero' },
      { type: 'buttons', children: [
        { type: 'button', id: 'cancel', title: 'Cancel', role: 'cancel' },
        { type: 'button', id: 'ok', title: 'Rename', role: 'primary' },
      ] },
    ],
  }, async (action, values, payload) => {
    if (action !== 'ok') return;
    const name = String(values.name ?? '').trim();
    if (!name) return;                         // keep the panel open
    console.log('renaming to', name);
    await refbin.ui.closePanel(payload.panel);
  });
});
```

## Patterns

**Localized messages**

```js
const strings = {
  en: { done: (n) => `Tagged ${n} items` },
  'zh-Hans': { done: (n) => `已标记 ${n} 个项目` },
  'zh-Hant': { done: (n) => `已標記 ${n} 個項目` },
};
const t = async () => strings[(await refbin.app.info()).language] ?? strings.en;
// later: await refbin.ui.notify((await t()).done(count));
```

**Web API with `network`**

```js
const res = await refbin.net.fetch('https://api.example.com/tags', {
  method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ ids }), responseType: 'json', timeout: 20,
});
if (res.status !== 200) throw new Error(`Service returned ${res.status}`);
```

**Settings that persist**: `await refbin.storage.set('prefs', { size: 3 })`,
`(await refbin.storage.get('prefs')) ?? defaults`.

## TypeScript

Compile to **one** ES2020 script without modules (`"module": "none"`, or a bundler emitting a
single IIFE) and point `main` at the output. Do not ship `node_modules`. Keep the
`/// <reference path="refbin.d.ts" />` line, or list `refbin.d.ts` in `tsconfig.json`.
