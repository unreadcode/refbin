# Engine B: a program over stdio JSON-RPC 2.0, with an optional web canvas

`"engine": "process"`. Choose engine B when the plugin needs a real language runtime or
library (Python image processing, a compiled tool, shell utilities), local files, or a rich web
UI (the canvas). The program runs as a separate process, never inside Refbin.

## Contents

- [Process lifecycle](#process-lifecycle)
- [Transport and messages](#transport-and-messages)
- [Python helper](#python-helper)
- [Other languages](#other-languages)
- [Canvas](#canvas)

## Process lifecycle

- Refbin starts the program when one of its commands runs: `interpreter main arguments…` (or
  `main arguments…` when there is no interpreter), working directory = the plugin folder.
- First message is the `initialize` request; then one `command.run` request per command.
- After `process.idleTimeout` seconds (default 20) with no command, canvas or request, Refbin
  sends a `shutdown` notification, closes stdin and terminates the program. **Exit when stdin
  closes.**
- A crash fails only the requests in flight; the next command starts the program again. The
  last stderr lines are shown to the user.
- Environment is minimal: `PATH` (system directories only), `HOME` (= the plugin's private
  data folder), `TMPDIR`, `LANG`, `REFBIN_PLUGIN_ID`, `REFBIN_PLUGIN_DATA` (same as `HOME`),
  `REFBIN_LANGUAGE` (`en` / `zh-Hans` / `zh-Hant`), `REFBIN_API_VERSION`. No `DYLD_*`, no user
  shell configuration, no `pip install`ed packages of the user's: depend on the standard
  library, or vendor pure-Python modules into the plugin folder.
- Write caches and other files to `REFBIN_PLUGIN_DATA`, never into the plugin folder.

## Transport and messages

- JSON-RPC 2.0, UTF-8, **one JSON object per line** on stdin/stdout. No `Content-Length`
  headers.
- **stdout carries protocol messages only.** Any stray `print` breaks the plugin. Logs go to
  **stderr**, which appears in Settings › Plugins › Console (Developer Mode).

| Direction | Message | Kind | Params → result |
|---|---|---|---|
| Refbin → plugin | `initialize` | request | `{ apiVersion, language, pluginID, permissions, appVersion }` → any object, e.g. `{ "protocol": 1 }` |
| Refbin → plugin | `command.run` | request | `{ command, context: { command, selection: [ids] } }` → the command's result (any JSON) |
| Refbin → plugin | `ui.action`, `ui.closed`, `canvas.message`, `canvas.closed` | notification | see [host-api.md](host-api.md#events-host--plugin) |
| Refbin → plugin | `$/cancel` | notification | the user pressed Stop; `ui.progress` also returns `cancelled: true` |
| Refbin → plugin | `shutdown` | notification | exit soon |
| plugin → Refbin | any host method ([host-api.md](host-api.md)) | request | Refbin replies with `result` or `error` |
| plugin → Refbin | any host method | notification | fire-and-forget, e.g. `log` |

The plugin **may call host methods while handling `command.run`**: send a request with your own
id (strings like `"py-1"` avoid clashes), wait for the response with that id, and queue any
notification or request that arrives meanwhile.

```
← {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"language":"en",…}}
→ {"jsonrpc":"2.0","id":1,"result":{"protocol":1}}
← {"jsonrpc":"2.0","id":2,"method":"command.run","params":{"command":"count","context":{"selection":["4","9"]}}}
→ {"jsonrpc":"2.0","id":"py-1","method":"selection.get","params":{}}
← {"jsonrpc":"2.0","id":"py-1","result":[{"id":"4",…},{"id":"9",…}]}
→ {"jsonrpc":"2.0","id":2,"result":{"count":2}}
```

Reply to an unknown request method with error `-32601`, to bad params with `-32602`, and to a
failure with `-32000` and a message for the user.

## Python helper

[`assets/hello-python/refbin_plugin.py`](../assets/hello-python/refbin_plugin.py) (standard
library only) implements the protocol. Copy it next to `main.py`; manifest:
`"main": "main.py"`, `"process": { "interpreter": "/usr/bin/python3" }`.

```python
from refbin_plugin import Plugin, RefbinError, log

plugin = Plugin()

@plugin.command("count")
def count(context):                         # context = {"command", "selection"}
    items = plugin.selection()              # = plugin.call("selection.get")
    log("selected", len(items))             # → stderr → plugin console
    for done, item in enumerate(items):
        if plugin.progress(done, len(items)):   # True once the user pressed Stop
            return {"stopped": True}
    plugin.call("items.update", {"ids": [i["id"] for i in items], "addTags": ["seen"]})
    plugin.notify("Done", "%d items" % len(items))
    return {"count": len(items)}

@plugin.on("canvas.message")
def on_canvas(message):
    log("page said", message)

plugin.run()                                 # serves until stdin closes
```

- `plugin.call(method, params)` returns the result or raises `RefbinError` (with `.code`).
- `plugin.language` is the user's language; `plugin.info` holds the rest of `initialize`.
- An exception in a handler is reported to the user; the traceback goes to the console.
- The helper redirects `sys.stdout` to stderr, so `print()` is safe for debugging.
- `/usr/bin/python3` is the macOS system Python (3.9 on some systems): avoid syntax newer than
  3.9 (`match`, `X | Y` type unions) and third-party packages.

## Other languages

Anything that reads lines from stdin and writes lines to stdout works: a shell script with
`/bin/zsh`, Swift with `/usr/bin/swift`, or a compiled executable as `main` (no `interpreter`,
mark it executable, and sign it if you distribute it). Keep stdout for protocol messages only.

## Canvas

Engine B only. Declare `"canvas": { "entry": "canvas/index.html", "width": 760, "height": 540 }`
and call `canvas.open`; Refbin opens a window with a `WKWebView` showing that page. It is
created on demand and destroyed (with its web process) when closed; the plugin then receives
`canvas.closed`.

The page cannot load remote resources (unless the plugin has `network`), navigate outside the
plugin folder, keep cookies or storage, or call the host API. Talk to the plugin instead:

```html
<meta http-equiv="Content-Security-Policy"
      content="default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; img-src 'self' data:">
<script>
  refbin.onmessage = (message) => { /* from canvas.post */ };
  button.onclick = () => refbin.post({ type: 'clicked', id: 42 });  // → canvas.message
</script>
```

Plugin side (Python):

```python
@plugin.command("open-board")
def open_board(context):
    plugin.call("canvas.open", {"title": "Board"})
    plugin.call("canvas.post", {"message": {"items": plugin.selection()}})

@plugin.on("canvas.message")
def on_message(message):
    if message.get("type") == "clicked":
        plugin.call("items.update", {"ids": [message["id"]], "addTags": ["picked"]})
```

Thumbnails: pass data the page needs in messages (e.g. colours, names, or `data:` URLs you
create from files read with the `files` permission); the page cannot read library files itself.
