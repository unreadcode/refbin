#!/usr/bin/env python3
"""Validate a Refbin plugin folder before installing or sharing it.

Checks manifest.json against the rules Refbin's plugin loader enforces, scans the folder for
unsafe content (symlinks leaving the folder, native libraries, node_modules, size), checks
syntax, and warns about permissions that do not match the code.

    python3 validate_plugin.py path/to/plugin            # static checks + syntax
    python3 validate_plugin.py path/to/plugin --run      # also start an engine B program and
                                                         # check its JSON-RPC handshake
    python3 validate_plugin.py path/to/plugin --json     # machine-readable report

Exit status: 0 when there are no errors (warnings allowed), 1 otherwise.
Standard library only; works with /usr/bin/python3 (3.9+).
"""

import argparse
import json
import os
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time

API_VERSION = 1
ID_PATTERN = re.compile(r"^[a-z0-9]+([.-][a-z0-9]+)+$")
ENGINES = {"javascript", "process"}
PERMISSIONS = {"selection", "files", "network", "cli"}
CONTEXTS = {"gallery", "menu"}
LANGUAGES = {"en", "zh-Hans", "zh-Hant"}
INTERPRETERS = {
    "/usr/bin/python3", "/bin/sh", "/bin/zsh", "/bin/bash",
    "/usr/bin/swift", "/usr/bin/ruby", "/usr/bin/perl", "/usr/bin/osascript",
}
FORBIDDEN_EXTENSIONS = {"dylib", "so", "bundle", "framework", "node", "asar", "exe", "dll", "plugin"}
MAX_BYTES = 256 * 1024 * 1024
TOP_LEVEL_KEYS = {
    "id", "name", "version", "apiVersion", "engine", "main", "description", "author",
    "homepage", "permissions", "commands", "process", "canvas",
}

# Host methods and the permission each needs (see references/host-api.md).
METHOD_PERMISSIONS = {
    "selection.get": "selection", "items.get": "selection", "items.update": "selection",
    "items.path": "files", "items.add": "files", "net.fetch": "network",
}


class Report:
    def __init__(self):
        self.errors = []
        self.warnings = []
        self.notes = []

    def error(self, message):
        self.errors.append(message)

    def warn(self, message):
        self.warnings.append(message)

    def note(self, message):
        self.notes.append(message)


# MARK: - Paths

def contained(root, relative, report, what):
    """Resolves `relative` inside `root` like Refbin does; None (and an error) if it escapes."""
    if not isinstance(relative, str) or not relative:
        report.error("%s must be a non-empty relative path." % what)
        return None
    if relative.startswith("/") or relative.startswith("~"):
        report.error("%s \"%s\" must be relative to the plugin folder." % (what, relative))
        return None
    resolved = os.path.realpath(os.path.join(root, relative))
    if not resolved.startswith(root + os.sep):
        report.error("%s \"%s\" points outside the plugin folder." % (what, relative))
        return None
    return resolved


def scan_tree(root, report):
    total = 0
    for directory, subdirectories, files in os.walk(root):
        for name in list(subdirectories):
            path = os.path.join(directory, name)
            relative = os.path.relpath(path, root)
            if name == "node_modules":
                report.error("%s: node_modules is not allowed (there is no Node.js runtime)." % relative)
                subdirectories.remove(name)
            elif name in (".git", "__pycache__", ".venv", "venv"):
                report.warn("%s: leave this folder out of the distributed plugin." % relative)
                subdirectories.remove(name)
            elif os.path.islink(path):
                check_link(root, path, relative, report)
                subdirectories.remove(name)
            elif name.rsplit(".", 1)[-1].lower() in FORBIDDEN_EXTENSIONS and "." in name:
                report.error("%s: native code bundles are not allowed." % relative)
        for name in files:
            path = os.path.join(directory, name)
            relative = os.path.relpath(path, root)
            if os.path.islink(path):
                check_link(root, path, relative, report)
                continue
            extension = name.rsplit(".", 1)[-1].lower() if "." in name else ""
            if extension in FORBIDDEN_EXTENSIONS:
                report.error("%s: native libraries and Node/Electron files (.%s) are not allowed." % (relative, extension))
            try:
                total += os.path.getsize(path)
            except OSError:
                pass
    if total > MAX_BYTES:
        report.error("The plugin is %.0f MB; the limit is 256 MB." % (total / 1e6))
    elif total > 20 * 1024 * 1024:
        report.warn("The plugin is %.0f MB; keep plugins small." % (total / 1e6))
    return total


def check_link(root, path, relative, report):
    target = os.path.realpath(path)
    if not target.startswith(root + os.sep):
        report.error("%s is a symlink pointing outside the plugin folder." % relative)


# MARK: - Manifest

def localized(value, what, report, required):
    if value is None:
        if required:
            report.error("\"%s\" is missing." % what)
        return ""
    if isinstance(value, str):
        if required and not value.strip():
            report.error("\"%s\" is empty." % what)
        return value
    if isinstance(value, dict):
        if not all(isinstance(k, str) and isinstance(v, str) for k, v in value.items()):
            report.error("\"%s\" must map language codes to strings." % what)
            return ""
        unknown = set(value) - LANGUAGES
        if unknown:
            report.warn("\"%s\" has unsupported languages %s (Refbin uses en, zh-Hans, zh-Hant)." % (what, sorted(unknown)))
        if "en" not in value:
            report.warn("\"%s\" has no \"en\" text, which Refbin falls back to." % what)
        missing = LANGUAGES - set(value)
        if missing and "en" in value:
            report.note("\"%s\" is not translated to %s." % (what, ", ".join(sorted(missing))))
        text = value.get("en") or next(iter(value.values()), "")
        if required and not text.strip():
            report.error("\"%s\" is empty." % what)
        return text
    report.error("\"%s\" must be a string or a {\"en\": …, \"zh-Hans\": …} dictionary." % what)
    return ""


def check_manifest(root, report):
    path = os.path.join(root, "manifest.json")
    if not os.path.isfile(path):
        report.error("manifest.json is missing.")
        return None
    try:
        with open(path, encoding="utf-8") as handle:
            manifest = json.load(handle)
    except (ValueError, UnicodeDecodeError) as error:
        report.error("manifest.json is not valid JSON: %s" % error)
        return None
    if not isinstance(manifest, dict):
        report.error("manifest.json must contain a JSON object.")
        return None

    for key in sorted(set(manifest) - TOP_LEVEL_KEYS):
        report.warn("Unknown manifest key \"%s\" is ignored." % key)

    plugin_id = manifest.get("id")
    if not isinstance(plugin_id, str):
        report.error("\"id\" is missing or not a string.")
    elif len(plugin_id) > 100 or not ID_PATTERN.match(plugin_id):
        report.error("\"id\" \"%s\" must look like com.example.my-plugin (lower-case letters and digits, "
                     "segments joined by '.' or '-', no '_')." % plugin_id)
    elif plugin_id.startswith("org.refbin."):
        report.warn("\"id\" uses Refbin's own prefix org.refbin.; use your own reverse-DNS prefix.")

    localized(manifest.get("name"), "name", report, required=True)
    if "description" in manifest:
        localized(manifest.get("description"), "description", report, required=False)
    if not isinstance(manifest.get("version"), str) or not manifest.get("version"):
        report.error("\"version\" is missing or not a string (e.g. \"1.0.0\").")

    api = manifest.get("apiVersion")
    if api is not None and (not isinstance(api, int) or isinstance(api, bool)):
        report.error("\"apiVersion\" must be an integer.")
    elif isinstance(api, int) and api > API_VERSION:
        report.error("\"apiVersion\" %d is newer than this Refbin supports (%d)." % (api, API_VERSION))

    engine = manifest.get("engine")
    if engine not in ENGINES:
        report.error("\"engine\" must be \"javascript\" or \"process\" (got %r). Node.js and Electron are not available." % (engine,))

    permissions = manifest.get("permissions", [])
    if not isinstance(permissions, list) or not all(isinstance(p, str) for p in permissions):
        report.error("\"permissions\" must be a list of strings.")
        permissions = []
    for permission in permissions:
        if permission not in PERMISSIONS:
            report.error("Unknown permission \"%s\" (use selection, files, network, cli)." % permission)
    if len(set(permissions)) != len(permissions):
        report.warn("\"permissions\" lists a permission twice.")

    check_commands(manifest.get("commands"), report)

    main = manifest.get("main")
    main_path = contained(root, main, report, "\"main\"") if main is not None else None
    if main is None:
        report.error("\"main\" is missing.")
    if main_path:
        extension = main_path.rsplit(".", 1)[-1].lower() if "." in os.path.basename(main_path) else ""
        if extension in FORBIDDEN_EXTENSIONS:
            report.error("\"main\" cannot be a native library or Node/Electron file.")
        if not os.path.isfile(main_path):
            report.error("\"main\" \"%s\" was not found in the plugin folder." % main)
            main_path = None

    process = manifest.get("process")
    canvas = manifest.get("canvas")
    if engine == "javascript":
        if main_path and not main_path.lower().endswith(".js"):
            report.error("JavaScript plugins need a .js main file.")
        if process is not None or canvas is not None:
            report.error("\"canvas\" and \"process\" are only available to process plugins (engine B). "
                         "Engine A uses native panels (ui.showPanel).")
    elif engine == "process":
        check_process(process, main_path, main, report)
        if canvas is not None:
            check_canvas(root, canvas, report)
        if "cli" not in permissions:
            report.note("Process plugins get the \"cli\" permission automatically; listing it makes the prompt explicit.")
    return manifest, main_path


def check_commands(commands, report):
    if commands is None:
        report.warn("No \"commands\": the plugin will not appear in any menu.")
        return
    if not isinstance(commands, list):
        report.error("\"commands\" must be a list.")
        return
    seen = set()
    for index, command in enumerate(commands):
        where = "commands[%d]" % index
        if not isinstance(command, dict):
            report.error("%s must be an object." % where)
            continue
        command_id = command.get("id")
        if not isinstance(command_id, str) or not command_id:
            report.error("%s.id is missing or empty." % where)
        elif command_id in seen:
            report.error("Command id \"%s\" is used twice." % command_id)
        else:
            seen.add(command_id)
        localized(command.get("title"), "%s.title" % where, report, required=True)
        contexts = command.get("contexts")
        if contexts is not None:
            if not isinstance(contexts, list) or not contexts or not all(c in CONTEXTS for c in contexts):
                report.error("%s.contexts must be a non-empty list of \"gallery\" and/or \"menu\"." % where)
        if "batch" in command and not isinstance(command["batch"], bool):
            report.error("%s.batch must be true or false." % where)
        minimum = command.get("minSelection")
        if minimum is not None and (not isinstance(minimum, int) or isinstance(minimum, bool) or minimum < 0):
            report.error("%s.minSelection must be a whole number ≥ 0." % where)


def check_process(process, main_path, main, report):
    if process is None:
        process = {}
    if not isinstance(process, dict):
        report.error("\"process\" must be an object.")
        return
    interpreter = process.get("interpreter")
    if interpreter is not None:
        if interpreter not in INTERPRETERS:
            report.error("Interpreter \"%s\" is not allowed. Use one of %s, or ship an executable as main."
                         % (interpreter, ", ".join(sorted(INTERPRETERS))))
    elif main_path and not os.access(main_path, os.X_OK):
        report.error("\"main\" \"%s\" is not executable: run chmod +x, or set process.interpreter." % main)
    arguments = process.get("arguments")
    if arguments is not None and (not isinstance(arguments, list) or not all(isinstance(a, str) for a in arguments)):
        report.error("process.arguments must be a list of strings.")
    timeout = process.get("idleTimeout")
    if timeout is not None and (not isinstance(timeout, (int, float)) or isinstance(timeout, bool) or timeout <= 0):
        report.error("process.idleTimeout must be a positive number of seconds.")


def check_canvas(root, canvas, report):
    if not isinstance(canvas, dict):
        report.error("\"canvas\" must be an object.")
        return
    entry = canvas.get("entry")
    path = contained(root, entry, report, "canvas.entry")
    if path and (not path.lower().endswith((".html", ".htm")) or not os.path.isfile(path)):
        report.error("canvas.entry must be an existing .html file in the plugin folder.")
    for key in ("width", "height"):
        value = canvas.get(key)
        if value is not None and (not isinstance(value, (int, float)) or isinstance(value, bool) or value < 200):
            report.error("canvas.%s must be a number of points (≥ 200)." % key)


# MARK: - Code checks

def read_text(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except (OSError, UnicodeDecodeError):
        return ""


def check_code(root, manifest, main_path, report):
    engine = manifest.get("engine")
    permissions = set(manifest.get("permissions") or [])
    commands = [c.get("id") for c in manifest.get("commands") or [] if isinstance(c, dict)]
    source = read_text(main_path) if main_path else ""
    sources = source
    if engine == "process" and os.path.isfile(os.path.join(root, "refbin_plugin.py")):
        sources += "\n" + read_text(os.path.join(root, "refbin_plugin.py"))

    # Permissions used vs declared.
    used = set()
    for method, permission in METHOD_PERMISSIONS.items():
        short = method.split(".", 1)[1]
        patterns = [method, "refbin.%s" % method]
        if method == "selection.get":
            patterns.append("plugin.selection(")
        if any(p in source for p in patterns) or (engine == "javascript" and ".%s(" % short in source and method.split(".")[0] in source):
            used.add(permission)
            if permission not in permissions:
                report.warn("The code calls %s, which needs the \"%s\" permission." % (method, permission))
    for permission in sorted((permissions & PERMISSIONS) - used - {"cli"}):
        report.note("\"%s\" is declared but no call that needs it was found; remove it if unused." % permission)

    if engine == "javascript" and main_path:
        for pattern, advice in ((r"\brequire\s*\(", "require() does not exist; put everything in one file"),
                                (r"^\s*import\s", "ES modules are not supported; bundle into one script"),
                                (r"(?<![.\w])fetch\s*\(", "use refbin.net.fetch instead of fetch()"),
                                (r"\bXMLHttpRequest\b", "use refbin.net.fetch"),
                                (r"\bdocument\.|\bwindow\.", "there is no DOM in engine A; use ui.showPanel"),
                                (r"\bprocess\.(env|argv|exit)", "there is no Node.js process object")):
            if re.search(pattern, source, re.MULTILINE):
                report.error("main.js: %s." % advice)
        for command in commands:
            if command and not re.search(r"commands\.register\(\s*['\"`]%s['\"`]" % re.escape(command), source):
                report.warn("Command \"%s\" is declared but refbin.commands.register('%s', …) was not found." % (command, command))
        check_javascript_syntax(main_path, report)

    if engine == "process" and main_path and main_path.endswith(".py"):
        uses_helper = "refbin_plugin" in source
        if uses_helper and not os.path.isfile(os.path.join(root, "refbin_plugin.py")):
            report.error("main.py imports refbin_plugin, but refbin_plugin.py is not in the plugin folder.")
        if uses_helper:
            for command in commands:
                if command and not re.search(r"\.command\(\s*['\"]%s['\"]" % re.escape(command), source):
                    report.warn("Command \"%s\" is declared but @plugin.command(\"%s\") was not found." % (command, command))
        elif re.search(r"^\s*print\(", source, re.MULTILINE) and "sys.stderr" not in source:
            report.warn("main.py prints to stdout, which is reserved for JSON-RPC; print to sys.stderr instead.")
        check_python_syntax(main_path, report)
        for name in ("refbin_plugin.py",):
            helper = os.path.join(root, name)
            if os.path.isfile(helper):
                check_python_syntax(helper, report)


def check_javascript_syntax(path, report):
    """Compiles main.js with JavaScriptCore (via osascript), the engine Refbin uses."""
    osascript = shutil.which("osascript") or "/usr/bin/osascript"
    if not os.path.exists(osascript):
        report.note("Skipped JavaScript syntax check (osascript not found).")
        return
    script = (
        "ObjC.import('Foundation');"
        "function run(argv) {"
        "  var s = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);"
        "  if (!s) return 'ERROR could not read file';"
        "  try { new Function(s.js); return 'OK'; }"
        "  catch (e) { return 'ERROR ' + (e.line || 0) + ' ' + e.name + ': ' + e.message; }"
        "}"
    )
    try:
        result = subprocess.run([osascript, "-l", "JavaScript", "-e", script, path],
                                capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        report.note("Skipped JavaScript syntax check (osascript did not run).")
        return
    output = (result.stdout or result.stderr).strip()
    match = re.match(r"ERROR (\d+) (.*)", output, re.S)
    if match:
        # new Function() wraps the source in two extra lines.
        lines = read_text(path).count("\n") + 1
        line = int(match.group(1)) - 2
        where = " (line %d)" % line if 0 < line <= lines else " (at the end of the file: check for an unclosed bracket)"
        report.error("%s: %s%s" % (os.path.basename(path), match.group(2), where))
    elif output.startswith("ERROR"):
        report.error("%s: %s" % (os.path.basename(path), output[6:]))
    elif output != "OK":
        report.note("JavaScript syntax check inconclusive: %s" % output[:200])


def check_python_syntax(path, report):
    """Compiles with the system Python (the interpreter Refbin starts), falling back to this one."""
    python = "/usr/bin/python3" if os.path.exists("/usr/bin/python3") else sys.executable
    code = "import sys; compile(open(sys.argv[1], encoding='utf-8').read(), sys.argv[1], 'exec')"
    try:
        result = subprocess.run([python, "-I", "-c", code, path], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        report.note("Skipped Python syntax check.")
        return
    if result.returncode != 0:
        lines = [line for line in result.stderr.strip().splitlines() if line.strip()]
        report.error("%s does not compile with %s: %s" % (os.path.basename(path), python, " ".join(lines[-3:])))


# MARK: - Handshake (engine B, --run)

def run_handshake(root, manifest, main_path, report, timeout=10.0):
    process = manifest.get("process") or {}
    interpreter = process.get("interpreter")
    command = ([interpreter] if interpreter else []) + [main_path] + list(process.get("arguments") or [])
    data = tempfile.mkdtemp(prefix="refbin-plugin-check-")
    environment = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": data, "TMPDIR": tempfile.gettempdir() + "/",
        "LANG": "en_US.UTF-8", "REFBIN_PLUGIN_ID": str(manifest.get("id")), "REFBIN_PLUGIN_DATA": data,
        "REFBIN_LANGUAGE": "en", "REFBIN_API_VERSION": str(API_VERSION),
    }
    try:
        child = subprocess.Popen(command, cwd=root, env=environment, stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as error:
        report.error("Could not start the program: %s" % error)
        shutil.rmtree(data, ignore_errors=True)
        return
    initialize = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
        "apiVersion": API_VERSION, "language": "en", "pluginID": manifest.get("id"),
        "permissions": manifest.get("permissions") or [], "appVersion": "validator"}}
    stdout_lines = []
    try:
        child.stdin.write((json.dumps(initialize) + "\n").encode())
        child.stdin.flush()
        deadline = time.time() + timeout
        answered = False
        buffer = b""
        while time.time() < deadline and not answered:
            ready, _, _ = select.select([child.stdout], [], [], 0.2)
            if not ready:
                if child.poll() is not None:
                    break
                continue
            chunk = os.read(child.stdout.fileno(), 65536)
            if not chunk:
                break
            buffer += chunk
            while b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                text = line.decode("utf-8", "replace").strip()
                if not text:
                    continue
                stdout_lines.append(text)
                try:
                    message = json.loads(text)
                except ValueError:
                    report.error("stdout must carry only JSON-RPC messages, but the program printed: %s" % text[:160])
                    continue
                if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
                    report.error("stdout line is not a JSON-RPC 2.0 message: %s" % text[:160])
                elif message.get("id") == 1 and "result" in message:
                    answered = True
                elif message.get("id") == 1 and "error" in message:
                    report.error("initialize returned an error: %s" % json.dumps(message["error"])[:200])
                    answered = True
        if not answered:
            report.error("The program did not answer \"initialize\" within %.0f s." % timeout)
        else:
            report.note("Handshake OK: the program answered initialize over stdout.")
        # Ask it to stop the way Refbin does: shutdown, then close stdin.
        try:
            child.stdin.write(b'{"jsonrpc":"2.0","method":"shutdown"}\n')
            child.stdin.flush()
            child.stdin.close()
        except (BrokenPipeError, OSError):
            pass
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            report.warn("The program did not exit within 5 s after stdin closed; exit when stdin reaches EOF.")
            child.kill()
            child.wait()
    finally:
        stderr = child.stderr.read().decode("utf-8", "replace") if child.stderr else ""
        if child.poll() is None:
            child.kill()
        shutil.rmtree(data, ignore_errors=True)
    if child.returncode not in (0, None, -9) and not stderr.strip():
        report.warn("The program exited with status %d." % child.returncode)
    tail = [line for line in stderr.strip().splitlines() if line.strip()][-8:]
    if tail and any("Traceback" in line or "Error" in line for line in tail):
        report.warn("stderr: " + " | ".join(tail))


# MARK: - Main

def validate(root, run=False):
    report = Report()
    root = os.path.realpath(root)
    if not os.path.isdir(root):
        report.error("%s is not a folder." % root)
        return report, None
    result = check_manifest(root, report)
    scan_tree(root, report)
    if result:
        manifest, main_path = result
        check_code(root, manifest, main_path, report)
        if run:
            if manifest.get("engine") == "process" and main_path and not report.errors:
                run_handshake(root, manifest, main_path, report)
            elif manifest.get("engine") == "javascript":
                report.note("--run starts engine B programs only; run JavaScript commands in Refbin (Developer Mode › Reload).")
        return report, manifest
    return report, None


def main(argv=None):
    parser = argparse.ArgumentParser(description="Validate a Refbin plugin folder.")
    parser.add_argument("plugin", help="path to the plugin folder (the one containing manifest.json)")
    parser.add_argument("--run", action="store_true", help="start an engine B program and check its handshake")
    parser.add_argument("--json", action="store_true", help="print a JSON report")
    arguments = parser.parse_args(argv)

    report, manifest = validate(arguments.plugin, run=arguments.run)
    if arguments.json:
        print(json.dumps({"ok": not report.errors, "errors": report.errors,
                          "warnings": report.warnings, "notes": report.notes}, ensure_ascii=False, indent=2))
    else:
        name = (manifest or {}).get("id") or os.path.basename(os.path.abspath(arguments.plugin))
        for message in report.errors:
            print("ERROR    " + message)
        for message in report.warnings:
            print("WARNING  " + message)
        for message in report.notes:
            print("NOTE     " + message)
        status = "FAILED" if report.errors else "OK"
        print("%s: %s (%d errors, %d warnings)" % (name, status, len(report.errors), len(report.warnings)))
    return 1 if report.errors else 0


if __name__ == "__main__":
    sys.exit(main())
