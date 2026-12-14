/// <reference path="../../references/refbin.d.ts" />
// Starter template for engine A. Copy this folder, change the id in manifest.json, then
// drag the folder onto Settings › Plugins (or put it in the plugins folder and Reload).

refbin.commands.register('count', async (context) => {
  const items = await refbin.selection.get();
  const bytes = items.reduce((sum, item) => sum + item.size, 0);
  console.log('selection', context.selection.length, 'items', bytes, 'bytes');
  await refbin.ui.notify('Hello', `${items.length} items, ${(bytes / 1e6).toFixed(1)} MB`);
  return { count: items.length, bytes };
});

refbin.commands.register('rate', async () => {
  const items = await refbin.selection.get();
  return new Promise((resolve) => {
    let panel;
    refbin.ui.showPanel({
      title: 'Rate',
      children: [
        { type: 'list', items: items.slice(0, 20).map((item) => ({ title: item.name, subtitle: item.ext, asset: item.id })), height: 160 },
        { type: 'segmented', id: 'rating', label: 'Rating', value: '5', options: ['1', '2', '3', '4', '5'] },
        { type: 'buttons', children: [
          { type: 'button', id: 'cancel', title: 'Cancel', role: 'cancel' },
          { type: 'button', id: 'apply', title: 'Apply', role: 'primary' },
        ] },
      ],
    }, async (action, values) => {
      if (action === 'apply') {
        await refbin.items.update(items.map((item) => item.id), { rating: Number(values.rating) });
        await refbin.ui.closePanel(panel);
      }
      resolve({ action });
    }).then((id) => { panel = id; });
  });
});
