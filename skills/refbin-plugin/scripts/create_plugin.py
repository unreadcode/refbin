#!/usr/bin/env python3
"""Create a new Refbin plugin from the skill's starter templates.

    python3 create_plugin.py --engine javascript --id com.example.tagger --name "Tagger" DEST
    python3 create_plugin.py --engine python --id com.example.board --name "Board" \\
        --name-zh-hans "看板" --name-zh-hant "看板" DEST

DEST is the new plugin folder (it must not exist or must be empty). To develop against a running
Refbin, use ~/Library/Application Support/Refbin/Plugins/<folder> and press Reload (⌘R) in
Settings › Plugins › Developer Mode.

Standard library only; works with /usr/bin/python3 (3.9+).
"""

import argparse
import json
import os
import re
import shutil
import sys

SKILL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATES = {"javascript": "hello-js", "python": "hello-python"}
ID_PATTERN = re.compile(r"^[a-z0-9]+([.-][a-z0-9]+)+$")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Create a Refbin plugin from a template.")
    parser.add_argument("destination", help="new plugin folder")
    parser.add_argument("--engine", choices=sorted(TEMPLATES), required=True,
                        help="javascript = engine A (JavaScriptCore); python = engine B (process + JSON-RPC)")
    parser.add_argument("--id", required=True, help="reverse-DNS id, e.g. com.example.my-plugin")
    parser.add_argument("--name", required=True, help="English name")
    parser.add_argument("--name-zh-hans", help="Simplified Chinese name")
    parser.add_argument("--name-zh-hant", help="Traditional Chinese name")
    parser.add_argument("--description", default="", help="one-line English description")
    parser.add_argument("--author", default="", help="author name")
    arguments = parser.parse_args(argv)

    if len(arguments.id) > 100 or not ID_PATTERN.match(arguments.id):
        parser.error("--id must look like com.example.my-plugin (lower-case letters and digits, '.' or '-', no '_').")
    destination = os.path.abspath(os.path.expanduser(arguments.destination))
    if os.path.exists(destination) and (not os.path.isdir(destination) or os.listdir(destination)):
        parser.error("%s already exists and is not empty." % destination)

    template = os.path.join(SKILL, "assets", TEMPLATES[arguments.engine])
    shutil.copytree(template, destination, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".DS_Store", "__pycache__"))

    manifest_path = os.path.join(destination, "manifest.json")
    with open(manifest_path, encoding="utf-8") as handle:
        manifest = json.load(handle)
    name = {"en": arguments.name}
    if arguments.name_zh_hans:
        name["zh-Hans"] = arguments.name_zh_hans
    if arguments.name_zh_hant:
        name["zh-Hant"] = arguments.name_zh_hant
    manifest["id"] = arguments.id
    manifest["name"] = name if len(name) > 1 else arguments.name
    manifest["version"] = "0.1.0"
    if arguments.description:
        manifest["description"] = arguments.description
    if arguments.author:
        manifest["author"] = arguments.author
    with open(manifest_path, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, ensure_ascii=False, indent=2)
        handle.write("\n")

    if arguments.engine == "javascript":
        # Editor types next to main.js.
        shutil.copy2(os.path.join(SKILL, "references", "refbin.d.ts"), os.path.join(destination, "refbin.d.ts"))
        main_js = os.path.join(destination, "main.js")
        with open(main_js, encoding="utf-8") as handle:
            source = handle.read()
        source = re.sub(r'/// <reference path="[^"]*refbin\.d\.ts" />', '/// <reference path="refbin.d.ts" />', source, count=1)
        with open(main_js, "w", encoding="utf-8") as handle:
            handle.write(source)

    print("Created %s plugin %s in %s" % (arguments.engine, arguments.id, destination))
    print("Next: edit manifest.json and %s, then run" % ("main.js" if arguments.engine == "javascript" else "main.py"))
    print("  python3 %s %s%s" % (os.path.join(SKILL, "scripts", "validate_plugin.py"), destination,
                                 " --run" if arguments.engine == "python" else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
