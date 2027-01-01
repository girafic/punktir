// For the tests of the app on tablets, see android_plugin.py. Every shape gets
// the name of what has just worked, so the layers tell how it went.
penpot.ui.open('Test plugin', 'index.html', { width: 340, height: 520 });

function endless(depth) {
  return endless(depth + 1) + 1;
}

penpot.ui.onMessage((message) => {
  if (message.type !== 'draw') return;
  const shape = penpot.createRectangle();
  shape.name = message.name;
  shape.fills = [{ fillColor: '#6911d4' }];
  shape.x = penpot.viewport.center.x;
  shape.y = penpot.viewport.center.y;
  if (message.name === 'Answer äöü') {
    // Too deep for the engine, but the app has to survive it.
    try {
      endless(0);
    } catch (error) {
      shape.name = 'Answer äöü ' + error.name;
    }
  }
  penpot.ui.sendMessage({ type: 'drawn', name: shape.name });
});

penpot.on('selectionchange', () => {
  penpot.ui.sendMessage({ type: 'selected', count: penpot.selection.length });
});
