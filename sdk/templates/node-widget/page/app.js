// The app injects window.slashvibe before any script on this page runs:
//   slashvibe.post(msg)      send to the plugin process, which receives it in page.onMessage
//   slashvibe.onMessage(fn)  receive what the plugin sends with page.post
(() => {
  const count = document.getElementById('count');
  const offline = document.getElementById('offline');

  // Messages the plugin sends before this page finished loading are kept and delivered now.
  slashvibe.post({ type: 'page.ready' });

  slashvibe.onMessage((message) => {
    // host.theme: the app switched between light and dark. The CSS variables are
    // already updated; there is nothing to do unless the page draws its own colors.
    if (message.type === 'host.pluginReady') slashvibe.post({ type: 'page.ready' });
    if (message.type !== 'state') return;
    count.textContent = message.count;
    offline.hidden = true;
  });

  for (const button of document.querySelectorAll('button')) {
    button.addEventListener('click', () => slashvibe.post({ type: button.dataset.change }));
  }
})();
