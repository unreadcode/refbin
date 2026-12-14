"""Palette Board — sample plugin for Refbin's process engine (engine B).

Refbin starts this program on demand and talks JSON-RPC 2.0 over stdin/stdout, one JSON
message per line. It is stopped again after a short idle period. Standard library only.
"""

import json
import sys
from collections import Counter

STRINGS = {
    "en": {
        "title": "Palette Board",
        "empty": "Select some items first.",
        "summary": "Selection Summary",
        "items": "{count} items, {size}",
        "formats": "Formats: {formats}",
        "tags": "Top tags: {tags}",
        "no_tags": "No tags",
        "stopped": "Stopped after {done} of {total} items.",
        "hint": "Click a swatch to tag the item with its colour name.",
        "tagged": "Tagged “{tag}”",
        "no_colors": "No colours yet — Refbin analyzes new items in the background.",
        "colors": {
            "red": "red", "orange": "orange", "yellow": "yellow", "green": "green", "cyan": "cyan", "blue": "blue",
            "purple": "purple", "pink": "pink", "brown": "brown", "black": "black", "white": "white", "gray": "gray",
        },
    },
    "zh-Hans": {
        "title": "色板看板",
        "empty": "请先选择项目。",
        "summary": "所选项目汇总",
        "items": "{count} 个项目，{size}",
        "formats": "格式：{formats}",
        "tags": "常用标签：{tags}",
        "no_tags": "无标签",
        "stopped": "已在处理 {done}/{total} 个项目后停止。",
        "hint": "点按色块，即可用颜色名为该项目添加标签。",
        "tagged": "已添加标签“{tag}”",
        "no_colors": "暂无颜色——Refbin 会在后台分析新项目。",
        "colors": {
            "red": "红色", "orange": "橙色", "yellow": "黄色", "green": "绿色", "cyan": "青色", "blue": "蓝色",
            "purple": "紫色", "pink": "粉色", "brown": "棕色", "black": "黑色", "white": "白色", "gray": "灰色",
        },
    },
    "zh-Hant": {
        "title": "色票看板",
        "empty": "請先選擇項目。",
        "summary": "所選項目彙總",
        "items": "{count} 個項目，{size}",
        "formats": "格式：{formats}",
        "tags": "常用標籤：{tags}",
        "no_tags": "無標籤",
        "stopped": "已在處理 {done}/{total} 個項目後停止。",
        "hint": "按一下色塊，即可用顏色名稱為該項目加上標籤。",
        "tagged": "已加上標籤「{tag}」",
        "no_colors": "尚無顏色——Refbin 會在背景分析新項目。",
        "colors": {
            "red": "紅色", "orange": "橙色", "yellow": "黃色", "green": "綠色", "cyan": "青色", "blue": "藍色",
            "purple": "紫色", "pink": "粉紅色", "brown": "棕色", "black": "黑色", "white": "白色", "gray": "灰色",
        },
    },
}


class Host:
    """Minimal JSON-RPC 2.0 peer over stdio."""

    def __init__(self):
        self.next_id = 1
        self.backlog = []
        self.cancelled = False

    def send(self, message):
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    def read(self):
        line = sys.stdin.readline()
        if not line:
            sys.exit(0)  # Refbin closed the pipe.
        return json.loads(line)

    def call(self, method, params=None):
        """Calls a Refbin API method and waits for its result."""
        request_id = "py-%d" % self.next_id
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params or {}})
        while True:
            message = self.read()
            if message.get("id") == request_id and "method" not in message:
                if "error" in message:
                    raise RuntimeError(message["error"].get("message", "error"))
                return message.get("result")
            if message.get("method") == "$/cancel":
                self.cancelled = True
            else:
                self.backlog.append(message)

    def notify(self, method, params=None):
        self.send({"jsonrpc": "2.0", "method": method, "params": params or {}})

    def reply(self, request_id, result=None, error=None):
        message = {"jsonrpc": "2.0", "id": request_id}
        if error is not None:
            message["error"] = error
        else:
            message["result"] = result
        self.send(message)

    def next_message(self):
        return self.backlog.pop(0) if self.backlog else self.read()


NAMED_COLORS = [
    ("red", (220, 40, 40)), ("orange", (240, 140, 30)), ("yellow", (240, 220, 50)), ("green", (60, 170, 70)),
    ("cyan", (40, 190, 200)), ("blue", (40, 90, 210)), ("purple", (130, 60, 190)), ("pink", (240, 130, 180)),
    ("brown", (130, 85, 50)), ("black", (20, 20, 20)), ("white", (245, 245, 245)), ("gray", (128, 128, 128)),
]


def color_name(rgb):
    def distance(other):
        # Weighted RGB distance ("redmean"), good enough for naming.
        r_mean = (rgb[0] + other[0]) / 2
        dr, dg, db = rgb[0] - other[0], rgb[1] - other[1], rgb[2] - other[2]
        return (2 + r_mean / 256) * dr * dr + 4 * dg * dg + (2 + (255 - r_mean) / 256) * db * db
    return min(NAMED_COLORS, key=lambda named: distance(named[1]))[0]


def human_size(size):
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1000 or unit == "GB":
            return ("%d %s" % (size, unit)) if unit == "B" else ("%.1f %s" % (size, unit))
        size /= 1000.0


class Plugin:
    def __init__(self, host):
        self.host = host
        self.language = "en"

    @property
    def strings(self):
        return STRINGS.get(self.language, STRINGS["en"])

    def initialize(self, params):
        self.language = params.get("language", "en")
        return {"name": "palette-board", "protocol": 1}

    def palette_board(self, context):
        items = self.host.call("selection.get")
        if not items:
            raise RuntimeError(self.strings["empty"])
        names = self.strings["colors"]
        board = []
        for item in items[:80]:
            swatches = []
            for entry in item.get("palettes", [])[:6]:
                rgb = entry["color"]
                swatches.append({
                    "hex": "#%02X%02X%02X" % tuple(rgb),
                    "ratio": entry.get("ratio", 0),
                    "name": names[color_name(rgb)],
                })
            board.append({"id": item["id"], "name": item["name"], "ext": item["ext"], "colors": swatches})
        self.host.call("canvas.open", {"title": self.strings["title"]})
        self.host.call("canvas.post", {"message": {
            "type": "board",
            "items": board,
            "strings": {key: self.strings[key] for key in ("hint", "tagged", "no_colors", "title")},
        }})
        return {"items": len(board)}

    def summary(self, context):
        items = self.host.call("selection.get")
        if not items:
            raise RuntimeError(self.strings["empty"])
        formats, tags, total = Counter(), Counter(), 0
        self.host.cancelled = False
        for index, item in enumerate(items):
            if index % 25 == 0:
                progress = self.host.call("ui.progress", {"done": index, "total": len(items)})
                if progress.get("cancelled") or self.host.cancelled:
                    message = self.strings["stopped"].format(done=index, total=len(items))
                    self.host.call("ui.notify", {"title": self.strings["summary"], "message": message})
                    return {"stopped": index}
            formats[item["ext"].upper()] += 1
            tags.update(item.get("tags", []))
            total += item.get("size", 0)
        self.host.call("ui.progress", {"done": len(items), "total": len(items)})
        lines = [
            self.strings["items"].format(count=len(items), size=human_size(total)),
            self.strings["formats"].format(formats=", ".join("%s %d" % pair for pair in formats.most_common())),
            self.strings["tags"].format(
                tags=", ".join(tag for tag, _ in tags.most_common(5)) or self.strings["no_tags"]),
        ]
        self.host.call("ui.notify", {"title": self.strings["summary"], "message": "\n".join(lines)})
        return {"count": len(items), "size": total, "formats": dict(formats)}

    def canvas_message(self, message):
        if message.get("type") == "tag":
            self.host.call("items.update", {"ids": [message["id"]], "addTags": [message["tag"]]})
            self.host.call("canvas.post", {"message": {"type": "tagged", "id": message["id"], "tag": message["tag"]}})


def main():
    host = Host()
    plugin = Plugin(host)
    commands = {"palette-board": plugin.palette_board, "summary": plugin.summary}
    while True:
        message = host.next_message()
        method, request_id = message.get("method"), message.get("id")
        params = message.get("params") or {}
        try:
            if method == "initialize":
                host.reply(request_id, plugin.initialize(params))
            elif method == "command.run":
                command = commands.get(params.get("command"))
                if command is None:
                    raise RuntimeError("Unknown command %s" % params.get("command"))
                host.reply(request_id, command(params.get("context") or {}))
            elif method == "canvas.message":
                plugin.canvas_message(params)
            elif method == "shutdown":
                return
            elif request_id is not None:
                host.reply(request_id, error={"code": -32601, "message": "Unknown method %s" % method})
        except Exception as error:  # Report instead of crashing.
            if request_id is not None:
                host.reply(request_id, error={"code": -32000, "message": str(error)})
            else:
                host.notify("log", {"level": "error", "message": str(error)})


if __name__ == "__main__":
    main()
