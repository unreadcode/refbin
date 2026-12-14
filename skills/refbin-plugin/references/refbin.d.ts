// Type definitions for the Refbin plugin API (engine A, JavaScriptCore). API version 1.
//
// Use in an editor: add `/// <reference path="refbin.d.ts" />` at the top of main.js, or
// list this file in tsconfig.json ("include"). Compile TypeScript to a single ES2020 file;
// there is no module loader, no `require`, no `fetch`, no DOM and no Node APIs.

declare namespace Refbin {
  type Permission = 'selection' | 'files' | 'network' | 'cli';
  type ItemID = string;
  type FolderID = string;

  interface AppInfo {
    name: 'Refbin';
    version: string;
    apiVersion: number;
    /** `en`, `zh-Hans` or `zh-Hant`. */
    language: string;
    pluginID: string;
    /** Permissions the user has granted. */
    permissions: Permission[];
  }

  interface PaletteEntry {
    /** sRGB, 0–255. */
    color: [number, number, number];
    /** Share of the image, 0–100. */
    ratio: number;
  }

  interface Item {
    id: ItemID;
    /** File name without extension. */
    name: string;
    /** Lower-case extension without the dot. */
    ext: string;
    /** Bytes. */
    size: number;
    width?: number;
    height?: number;
    tags: string[];
    folders: FolderID[];
    /** 1–5; absent when unrated. */
    star?: number;
    /** Note. */
    annotation: string;
    /** Source URL, or "". */
    url: string;
    isDeleted: boolean;
    /** Import date, ms since 1970. */
    btime: number;
    /** File modification date, ms since 1970. */
    mtime: number;
    modificationTime: number;
    lastModified: number;
    /** Dominant colours (empty until Refbin has analyzed the image). */
    palettes: PaletteEntry[];
    /** Absolute file path; only present with the `files` permission. */
    path?: string;
  }

  interface ItemChanges {
    /** 0–5. */
    rating?: number;
    note?: string;
    /** "" removes it. */
    sourceURL?: string;
    /** Replaces all tags. */
    tags?: string[];
    addTags?: string[];
    removeTags?: string[];
  }

  interface AddOptions {
    /** Absolute path of a file to copy in (needs `files`). */
    path?: string;
    /** http(s) URL to download (needs `files` + `network`), or a `data:` URL (needs `files`). */
    url?: string;
    name?: string;
    sourceURL?: string;
    note?: string;
    tags?: string[];
    rating?: number;
    folderId?: FolderID;
  }

  interface Folder {
    id: FolderID;
    name: string;
    children: Folder[];
    [key: string]: unknown;
  }

  interface FetchOptions {
    method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE' | 'HEAD';
    headers?: Record<string, string>;
    body?: string;
    /** Seconds, default 30. */
    timeout?: number;
    /** How `body` of the response is returned. Default `text`. */
    responseType?: 'text' | 'json' | 'base64';
  }

  interface FetchResponse<Body = unknown> {
    status: number;
    /** Lower-case names. */
    headers: Record<string, string>;
    body: Body;
  }

  /** What a command handler receives. */
  interface CommandContext {
    command: string;
    /** Ids of the items selected when the command was chosen. */
    selection: ItemID[];
  }

  // MARK: Panel schema (rendered as native SwiftUI)

  type TextStyle = 'body' | 'headline' | 'caption' | 'secondary' | 'monospaced';
  type ButtonRole = 'normal' | 'primary' | 'cancel' | 'destructive';
  type PickerOption = string | { value: string | number; label?: string };
  interface ListItem {
    id?: string;
    title: string;
    subtitle?: string;
    /** Item id: shows that item's thumbnail. */
    asset?: ItemID | number;
    /** SF Symbol name. */
    symbol?: string;
  }

  type UINode =
    | { type: 'text'; text: string; style?: TextStyle }
    | { type: 'textField' | 'textArea'; id: string; label?: string; placeholder?: string; value?: string; multiline?: boolean }
    | { type: 'toggle'; id: string; label?: string; value?: boolean }
    | { type: 'picker' | 'segmented'; id: string; label?: string; value?: string | number; options: PickerOption[] }
    | { type: 'slider'; id: string; label?: string; min?: number; max?: number; step?: number; value?: number }
    | { type: 'list'; id?: string; items: (ListItem | string)[]; selectable?: boolean; height?: number }
    /** Buttons send `ui.action` with their id; `role: 'cancel'` closes the panel. */
    | { type: 'button'; id: string; title: string; role?: ButtonRole; disabled?: boolean }
    /** `value` 0–1, or omitted for an indeterminate spinner. */
    | { type: 'progress'; value?: number; label?: string }
    | { type: 'image'; symbol: string }
    | { type: 'divider' }
    | { type: 'group' | 'row'; label?: string; children: UINode[] }
    | { type: 'section'; title?: string; children: UINode[] }
    /** A row of buttons; as the last node it becomes the panel's footer. */
    | { type: 'buttons'; children: UINode[] };

  interface PanelSchema {
    /** Reuse an id to replace an open panel (see `ui.updatePanel`). */
    id?: string;
    title: string;
    width?: number;
    children: UINode[];
  }

  /** Current values of all inputs, keyed by their ids. Lists with `selectable` give an array of ids. */
  type PanelValues = Record<string, string | number | boolean | string[]>;
  /** `action` is a button id, or `close` when the user dismissed the panel. */
  type PanelHandler = (action: string, values: PanelValues, payload: unknown) => unknown | Promise<unknown>;

  type EventName = 'ui.action' | 'ui.closed';

  interface API {
    /** Calls any host method by name (see references/host-api.md). */
    call<T = unknown>(method: string, params?: unknown): Promise<T>;
    app: { info(): Promise<AppInfo> };
    commands: {
      /** Registers the handler of a command declared in manifest.json. Its return value is the command's result. */
      register(id: string, handler: (context: CommandContext) => unknown | Promise<unknown>): void;
    };
    /** Needs `selection`. */
    selection: { get(): Promise<Item[]> };
    items: {
      /** Needs `selection`. */
      get(ids: ItemID | ItemID[]): Promise<Item[]>;
      /** Needs `selection`. Resolves to the updated items. */
      update(ids: ItemID | ItemID[], changes: ItemChanges): Promise<Item[]>;
      /** Needs `files`. */
      path(id: ItemID): Promise<string>;
      /** Needs `files` (and `network` for http URLs). Resolves to the new item's id. */
      add(options: AddOptions): Promise<ItemID>;
    };
    folders: { list(): Promise<Folder[]> };
    /** Needs `network`. */
    net: { fetch<Body = string>(url: string, options?: FetchOptions): Promise<FetchResponse<Body>> };
    /** Per-plugin JSON key–value store (4 MB). */
    storage: {
      get<T = unknown>(key: string): Promise<T | null>;
      set(key: string, value: unknown): Promise<null>;
    };
    ui: {
      notify(title: string, message?: string): Promise<null>;
      /** Shows batch progress. Resolves to `true` once the user pressed Stop: return early then. */
      progress(done: number, total: number, message?: string): Promise<boolean>;
      /** Resolves to the panel id. */
      showPanel(schema: PanelSchema, onAction?: PanelHandler): Promise<string>;
      updatePanel(id: string, schema: PanelSchema): Promise<string>;
      closePanel(id: string): Promise<null>;
    };
    on(event: EventName, handler: (payload: any) => unknown): void;
  }
}

declare const refbin: Refbin.API;

/** Output goes to Settings › Plugins › Console (Developer Mode). */
declare const console: {
  log(...values: unknown[]): void;
  info(...values: unknown[]): void;
  debug(...values: unknown[]): void;
  warn(...values: unknown[]): void;
  error(...values: unknown[]): void;
};

declare function setTimeout(handler: () => void, milliseconds?: number): number;
declare function clearTimeout(id: number): void;
