"""refbin_plugin — a tiny helper for Refbin process plugins (engine B). Standard library only.

Copy this file next to your plugin's main script. Refbin starts the program on demand and
exchanges JSON-RPC 2.0 messages with it over stdin/stdout, one JSON object per line.
Anything printed to stderr appears in Refbin's plugin console (Developer Mode); never
print to stdout yourself, it is the protocol channel.

    from refbin_plugin import Plugin

    plugin = Plugin()

    @plugin.command("hello")
    def hello(context):
        items = plugin.call("selection.get")
        plugin.notify("Hello", "%d items selected" % len(items))
        return {"count": len(items)}

    plugin.run()
"""

import json
import sys
import traceback

__all__ = ["Plugin", "RefbinError", "log"]

PROTOCOL_VERSION = 1


class RefbinError(Exception):
    """An error returned by Refbin for a host call (unknown method, missing permission, …)."""

    def __init__(self, message, code=None, data=None):
        super().__init__(message)
        self.code = code
        self.data = data


def log(*values):
    """Writes to stderr, which Refbin shows in the plugin console."""
    print(*values, file=sys.stderr, flush=True)


class Plugin:
    def __init__(self):
        self._commands = {}
        self._handlers = {}
        self._backlog = []
        self._next_id = 1
        self.cancelled = False
        #: Filled in by `initialize`: language, apiVersion, pluginID, permissions, appVersion.
        self.info = {}
        self._out = sys.stdout
        # Keep stray print() calls out of the protocol channel.
        sys.stdout = sys.stderr

    # MARK: - Registration

    def command(self, command_id):
        """Decorator: handles a command declared in manifest.json. The return value
        (anything JSON-serializable) is the command's result; raising shows an error."""
        def register(function):
            self._commands[command_id] = function
            return function
        return register

    def on(self, event):
        """Decorator: handles a notification from Refbin: `ui.action`, `ui.closed`,
        `canvas.message`, `canvas.closed`. The handler gets the payload dict."""
        def register(function):
            self._handlers.setdefault(event, []).append(function)
            return function
        return register

    @property
    def language(self):
        return self.info.get("language", "en")

    # MARK: - Calling Refbin

    def call(self, method, params=None):
        """Calls a host method and returns its result. Raises RefbinError on failure."""
        request_id = "py-%d" % self._next_id
        self._next_id += 1
        self._send({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params if params is not None else {}})
        while True:
            message = self._read()
            if "method" not in message and message.get("id") == request_id:
                if "error" in message:
                    error = message["error"] or {}
                    raise RefbinError(error.get("message", "error"), error.get("code"), error.get("data"))
                return message.get("result")
            if message.get("method") == "$/cancel":
                self.cancelled = True
            else:
                # A notification or request that arrived meanwhile: handle it later.
                self._backlog.append(message)

    def notify(self, title, message=None):
        return self.call("ui.notify", {"title": title, "message": message})

    def progress(self, done, total, message=None):
        """Updates batch progress. Returns True once the user pressed Stop."""
        result = self.call("ui.progress", {"done": done, "total": total, "message": message}) or {}
        return bool(result.get("cancelled")) or self.cancelled

    def selection(self):
        return self.call("selection.get")

    # MARK: - Loop

    def run(self):
        """Serves Refbin until it closes stdin or sends `shutdown`."""
        while True:
            message = self._backlog.pop(0) if self._backlog else self._read()
            method = message.get("method")
            if method is None:
                continue  # a stray response
            params = message.get("params") or {}
            if "id" in message:
                self._handle_request(message["id"], method, params)
            elif method == "shutdown":
                return
            elif method == "$/cancel":
                self.cancelled = True
            else:
                for handler in self._handlers.get(method, []):
                    try:
                        handler(params)
                    except Exception:
                        log(traceback.format_exc())

    def _handle_request(self, request_id, method, params):
        try:
            if method == "initialize":
                self.info = dict(params)
                result = {"protocol": PROTOCOL_VERSION}
            elif method == "command.run":
                name = params.get("command")
                function = self._commands.get(name)
                if function is None:
                    raise RefbinError('Command "%s" is not registered.' % name, -32601)
                self.cancelled = False
                result = function(params.get("context") or {})
            else:
                raise RefbinError('Unknown method "%s".' % method, -32601)
            self._send({"jsonrpc": "2.0", "id": request_id, "result": result})
        except Exception as error:  # report, keep serving
            if not isinstance(error, RefbinError):
                log(traceback.format_exc())
            code = getattr(error, "code", None) or -32000
            self._send({"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": str(error)}})

    def _send(self, message):
        self._out.write(json.dumps(message, ensure_ascii=False) + "\n")
        self._out.flush()

    def _read(self):
        line = sys.stdin.readline()
        if not line:
            sys.exit(0)  # Refbin closed the pipe
        line = line.strip()
        if not line:
            return {}
        return json.loads(line)
