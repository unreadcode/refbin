# Host API (both engines)

Both engines call the same methods with the same JSON parameters.

- Engine A: wrapped as `refbin.*` functions (typed in [refbin.d.ts](refbin.d.ts));
  `refbin.call(method, params)` calls any method by name.
- Engine B: send them as JSON-RPC 2.0 requests on stdout (see
  [engine-b-process.md](engine-b-process.md)); the Python helper wraps them as `plugin.call(...)`.

## Methods

| Method | Permission | Params | Result |
|---|---|---|---|
| `app.info` | – | – | `{ name, version, apiVersion, language, pluginID, permissions }` |
| `log` | – | `{ level?, message }` | `null`. Levels: `info`, `debug`, `warning`, `error` |
| `selection.get` | `selection` | – | `Item[]` in selection order |
| `items.get` | `selection` | `{ ids: string[] }` or `{ id }` | `Item[]` |
| `items.update` | `selection` | `{ ids, rating?, note?, sourceURL?, tags?, addTags?, removeTags? }` | updated `Item[]` |
| `items.path` | `files` | `{ id }` | absolute file path (string) |
| `items.add` | `files` (+ `network` for http URLs) | `{ path }` or `{ url }`, plus `name?, sourceURL?, note?, tags?, rating?, folderId?` | new item id (string) |
| `folders.list` | – | – | folder tree `{ id, name, children, … }[]` |
| `net.fetch` | `network` | `{ url, method?, headers?, body?, timeout?, responseType?: "text" \| "json" \| "base64" }` | `{ status, headers, body }`, ≤ 32 MB |
| `ui.notify` | – | `{ title, message? }` | `null` |
| `ui.progress` | – | `{ done, total, message? }` | `{ cancelled }`; stop when `true` |
| `ui.showPanel` | – | panel schema ([engine-a-javascript.md](engine-a-javascript.md#panels-declarative-native-ui)) | panel id |
| `ui.closePanel` | – | `{ id }` | `null` |
| `canvas.open` | – | `{ title?, width?, height? }` | `null`; engine B with `canvas` in the manifest |
| `canvas.post` | – | `{ message }` | `null`; delivered to `refbin.onmessage` in the page |
| `canvas.close` | – | – | `null` |
| `storage.get` | – | `{ key }` | stored JSON value or `null` |
| `storage.set` | – | `{ key, value }` | `null`; per-plugin, 4 MB in total |

`items.update` semantics: `tags` replaces all tags; `addTags`/`removeTags` edit them; `rating`
is 0–5 (0 clears); `sourceURL: ""` clears it.

## Item

```jsonc
{
  "id": "42", "name": "sunset", "ext": "jpg", "size": 123456, "width": 1920, "height": 1080,
  "tags": ["sky"], "folders": ["3"], "star": 4, "annotation": "note", "url": "https://source",
  "isDeleted": false, "btime": 1700000000000, "mtime": 1700000000000,
  "palettes": [{ "color": [12, 34, 56], "ratio": 41.5 }],
  "path": "/…/sunset.jpg"               // only with the "files" permission
}
```

- Ids are strings. Times are milliseconds since 1970.
- `name` has no extension; `ext` is lower-case.
- `star` is absent when the item is unrated; `annotation` is the note; `url` the source URL.
- `width`/`height` may be absent until Refbin has read the file; `palettes` is empty until the
  background analysis has run.

## Events (host → plugin)

| Event | Payload | When |
|---|---|---|
| `ui.action` | `{ panel, action, values }` | a non-cancel panel button was pressed (`action` = the button id) |
| `ui.closed` | `{ panel }` | the user closed a panel (Cancel button or Esc) |
| `canvas.message` | whatever the page posted | the canvas page called `refbin.post(message)` |
| `canvas.closed` | `{}` | the canvas window was closed |

Engine A receives the `ui.*` events through the callback passed to `ui.showPanel` (canvas events are engine B only);
engine B receives them as JSON-RPC notifications.

## Errors

| Code | Meaning |
|---|---|
| `-32601` | unknown method |
| `-32602` | invalid params |
| `-32000` | the call failed (message explains) |
| `-32001` | missing permission |
| `-32800` | request cancelled (the user pressed Stop) |

In engine A these reject the promise with an `Error` whose message is the error text.
