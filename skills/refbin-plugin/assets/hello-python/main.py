"""Starter template for engine B. Copy this folder (with refbin_plugin.py), change the id in
manifest.json, then drag the folder onto Settings › Plugins."""

from refbin_plugin import Plugin, log

plugin = Plugin()


@plugin.command("count")
def count(context):
    items = plugin.selection()
    size = sum(item["size"] for item in items)
    log("count:", len(items), "items")  # shows up in the plugin console
    plugin.notify("Hello", "%d items, %.1f MB" % (len(items), size / 1e6))
    return {"count": len(items), "bytes": size}


@plugin.command("tag-by-format")
def tag_by_format(context):
    items = plugin.selection()
    for index, item in enumerate(items):
        if plugin.progress(index, len(items)):
            return {"stopped": index}
        plugin.call("items.update", {"ids": [item["id"]], "addTags": [item["ext"].upper()]})
    plugin.progress(len(items), len(items))
    return {"tagged": len(items)}


if __name__ == "__main__":
    plugin.run()
