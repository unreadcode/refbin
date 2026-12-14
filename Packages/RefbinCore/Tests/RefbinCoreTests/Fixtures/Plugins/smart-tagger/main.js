// Smart Tagger — sample plugin for Refbin's JavaScript engine (engine A).
// Runs in JavaScriptCore: only the `refbin.*` API is available (no file system, no network).

const STRINGS = {
  en: {
    landscape: 'landscape', portrait: 'portrait', square: 'square',
    title: 'Edit Tags', selected: (n) => (n === 1 ? '1 item selected' : `${n} items selected`),
    tags: 'Tags', placeholder: 'Comma-separated, e.g. moodboard, blue',
    replace: 'Replace existing tags', rating: 'Rating', keep: 'Keep',
    apply: 'Apply', cancel: 'Cancel',
    tagged: (n) => (n === 1 ? 'Tagged 1 item by orientation.' : `Tagged ${n} items by orientation.`),
    updated: (n) => (n === 1 ? 'Updated 1 item.' : `Updated ${n} items.`),
    orientation: 'Tag by Orientation',
  },
  'zh-Hans': {
    landscape: '横向', portrait: '竖向', square: '方形',
    title: '编辑标签', selected: (n) => `已选择 ${n} 个项目`,
    tags: '标签', placeholder: '用逗号分隔，例如：灵感板, 蓝色',
    replace: '替换现有标签', rating: '评分', keep: '保持',
    apply: '应用', cancel: '取消',
    tagged: (n) => `已按方向为 ${n} 个项目添加标签。`,
    updated: (n) => `已更新 ${n} 个项目。`,
    orientation: '按方向添加标签',
  },
  'zh-Hant': {
    landscape: '橫向', portrait: '直向', square: '方形',
    title: '編輯標籤', selected: (n) => `已選擇 ${n} 個項目`,
    tags: '標籤', placeholder: '以逗號分隔，例如：靈感板, 藍色',
    replace: '取代現有標籤', rating: '評分', keep: '保持',
    apply: '套用', cancel: '取消',
    tagged: (n) => `已依方向為 ${n} 個項目加上標籤。`,
    updated: (n) => `已更新 ${n} 個項目。`,
    orientation: '依方向加上標籤',
  },
};

async function strings() {
  const info = await refbin.app.info();
  return STRINGS[info.language] || STRINGS.en;
}

function orientation(item, t) {
  if (!item.width || !item.height) return null;
  const ratio = item.width / item.height;
  if (ratio > 1.05) return t.landscape;
  if (ratio < 0.95) return t.portrait;
  return t.square;
}

// Batch command: reports progress and stops when the user presses Stop.
refbin.commands.register('orientation-tags', async () => {
  const t = await strings();
  const items = await refbin.selection.get();
  let tagged = 0;
  for (let index = 0; index < items.length; index++) {
    const item = items[index];
    if (await refbin.ui.progress(index, items.length, item.name)) break;
    const tag = orientation(item, t);
    if (tag) {
      await refbin.items.update(item.id, { addTags: [tag] });
      tagged++;
    }
  }
  await refbin.ui.progress(items.length, items.length);
  await refbin.ui.notify(t.orientation, t.tagged(tagged));
  return { tagged };
});

// Native panel built from a JSON schema; Refbin renders it with SwiftUI.
refbin.commands.register('tag-panel', async () => {
  const t = await strings();
  const items = await refbin.selection.get();
  const common = items.length
    ? items[0].tags.filter((tag) => items.every((item) => item.tags.includes(tag)))
    : [];

  const panel = {
    title: t.title,
    width: 420,
    body: [
      { type: 'text', text: t.selected(items.length), style: 'secondary' },
      {
        type: 'list', id: 'items', height: 150,
        items: items.slice(0, 100).map((item) => ({
          id: item.id, title: `${item.name}.${item.ext}`, subtitle: item.tags.join(', '), asset: item.id,
        })),
      },
      { type: 'textField', id: 'tags', label: t.tags, placeholder: t.placeholder, value: common.join(', ') },
      { type: 'toggle', id: 'replace', label: t.replace, value: false },
      {
        type: 'segmented', id: 'rating', label: t.rating, value: 'keep',
        options: [{ value: 'keep', label: t.keep }, '0', '1', '2', '3', '4', '5'],
      },
      {
        type: 'buttons',
        children: [
          { type: 'button', id: 'cancel', title: t.cancel, role: 'cancel' },
          { type: 'button', id: 'apply', title: t.apply, role: 'primary' },
        ],
      },
    ],
  };

  const id = await refbin.ui.showPanel(panel, async (action, values) => {
    if (action !== 'apply') return;
    const tags = String(values.tags || '')
      .split(/[,，、]/)
      .map((tag) => tag.trim())
      .filter(Boolean);
    const changes = values.replace ? { tags } : { addTags: tags };
    if (values.rating !== 'keep') changes.rating = Number(values.rating);
    await refbin.items.update(items.map((item) => item.id), changes);
    await refbin.ui.closePanel(id);
    await refbin.ui.notify(t.title, t.updated(items.length));
  });
  return { panel: id };
});
