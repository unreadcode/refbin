# Refbin Local REST API

Settings › Local API starts an HTTP server on `127.0.0.1:42800` (the port is configurable).
Endpoints live under `/api/v1/` (the unversioned `/api/` prefix is accepted too). Responses
are `{"status": "success", "data": …}` or `{"status": "error", "message": …}`.

| Method | Path | Body / query |
|---|---|---|
| GET | `/api/v1/application/info` | — (no token needed) |
| GET | `/api/v1/library/info` | — |
| GET | `/api/v1/item/list` | `limit`, `offset`, `keyword`, `ocr`, `ext`, `tags`, `folders`, `smartFolder`, `star` (minimum), `color` (hex), `colorTolerance`, `orderBy` |
| GET | `/api/v1/item/info` | `id` (includes `filePath`) |
| GET | `/api/v1/item/similar` | `id`, `limit` |
| GET | `/api/v1/item/thumbnail` | `id`, `raw=1` for the image bytes |
| POST | `/api/v1/item/addFromURL` · `addFromURLs` | `url` (http/https/`data:`), `name`, `website`, `annotation`, `tags`, `star`, `headers`, `folderId` |
| POST | `/api/v1/item/addFromPath` · `addFromPaths` | `path`, same metadata fields |
| POST | `/api/v1/item/update` | `id`, `tags`, `addTags`, `removeTags`, `annotation`, `url`, `star` |
| POST | `/api/v1/item/updateMany` | `itemIds` (max 500) and the same fields as `item/update`; returns `updated` (items changed) and `changeId` (`null` when nothing changed). Nothing is changed if an id is unknown |
| POST | `/api/v1/item/moveToTrash` | `itemIds` |
| POST | `/api/v1/item/deletePermanently` | `itemIds` (max 500). Waits for the user to approve with Touch ID or the Mac password in Refbin; `403` with `reason` `denied` / `timeout` when they don't, and nothing is deleted |
| GET | `/api/v1/folder/list` | — |
| POST | `/api/v1/folder/create` · `rename` | `folderName`, `parent` · `folderId`, `newName` |
| GET | `/api/v1/tag/list` | — (name, count, group) |
| GET | `/api/v1/smartFolder/list` | — |

```bash
TOKEN=$(cat ~/Library/Application\ Support/Refbin/LocalAPI/token)
curl -H "Authorization: Bearer $TOKEN" "http://localhost:42800/api/v1/item/list?limit=10"
```

The token can also be sent as `X-Refbin-Token` or `?token=`. Only clients on this Mac that
address the server as `localhost` are served.

## History

Every change to items' tags, rating, note, source URL, file name or trash state is recorded
in Refbin's History (Edit › Show History, ⌘Y) with its values before and after, and can be
undone there. Each request is one entry, named after the caller's `User-Agent`; one
`item/updateMany` call is one entry however many items it changes. Undo leaves alone any
item that was changed again since. History is kept for 90 days.

## refbin-mcp

| Tool | Does |
|---|---|
| `search_assets` | keyword, OCR text, tags, colour, minimum rating, folder, smart folder, format |
| `find_similar_assets` · `get_asset_info` | visual similarity · full details, file path, optional thumbnail |
| `list_folders` · `list_tags` · `list_smart_folders` | library structure |
| `import_from_path` · `import_from_url` · `create_folder` | add content |
| `update_asset` | tags (set / add / remove), rating, note, source URL |
| `update_assets` | the same change to up to 500 items, recorded as one undoable History entry |
| `move_to_trash` | the default removal: reversible from Refbin's trash |
| `delete_permanently` | irreversible; Refbin asks for Touch ID or the Mac password and deletes nothing if you cancel or don't answer within 45 seconds |

Changes made through refbin-mcp appear in History under the AI client's name (from MCP
`initialize`), so you can see what an assistant changed and undo it in one step.

The MCP server reads the port and token from Refbin, so the token never ends up in another
app's config. Environment overrides:

| Variable | Effect |
|---|---|
| `REFBIN_API_URL` | API base URL (loopback addresses only) |
| `REFBIN_API_TOKEN` | API token |
| `REFBIN_MCP_LOG=debug` | log to stderr |

`refbin-mcp --check` tests the connection.
