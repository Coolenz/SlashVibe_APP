# The page: a web page inside the app

A plugin can ship a web page. The app lists the plugin in its sidebar, and when
the user opens it, shows your page in the main area under a header it draws
itself. The page is plain HTML, CSS and JavaScript. It talks to your plugin
process through a small bridge.

- **Authority.** The page channel is specified in
  `docs/modules/Plugins/plugin-link-v1.md`, section "In-App
  page" (written for the host team). What the app injects and allows
  comes from its implementation,
  `Sources/SlashVibeApp/Features/Plugins/PluginPageHost.swift`. If this page
  disagrees with either, they win and this page has a bug.
- **Related pages.** [manifest.md](manifest.md#5-page-a-web-page-in-the-app) for
  declaring the page, [protocol.md](protocol.md#45-app-page-and-sidebar) for the
  messages.

## 1. Declare it

In `manifest.json`:

```json
"page": { "title": "Notes", "entry": "page/index.html" }
```

| Field | Required | Description |
|---|---|---|
| `title` | yes | The header the app draws above your page |
| `entry` | yes | The HTML file, relative to the plugin directory |
| `icon` | no | An image for the plugin in the app's sidebar |

## 2. When the page exists

| Situation | What the user sees |
|---|---|
| The plugin is running | Your page |
| The plugin is starting | A placeholder, then your page |
| The plugin is disabled or not running | A panel with a **Start** button, instead of your page |
| The plugin cannot start | The same panel with a **Manage plugins** button directing the user to check what it needs |
| The page failed to load | A **Retry** button |
| The plugin restarts | The page is loaded again from scratch |

The page has no memory of its own between loads. **Keep the state in the plugin
process and let the page ask for it** (section 4).

## 3. The bridge

Before any script of your page runs, the app defines `window.slashvibe`:

```js
window.slashvibe = {
  post(msg) { /* sends msg to your plugin process */ },
  onMessage(fn) { /* calls fn with every message the plugin sends */ }
};
```

| Member | Direction | Description |
|---|---|---|
| `slashvibe.post(message)` | page → plugin | `message` is any JSON value. Your plugin receives it from `page.onMessage`. |
| `slashvibe.onMessage(fn)` | plugin → page | `fn` is called with everything your plugin sends with `page.post`, and with the app's own messages (section 5). Register as many as you like. |

- A listener that throws is logged to the page's console and does not stop the
  other listeners.
- Only the top-level page can post. A page embedded in an `<iframe>` cannot
  reach your plugin.
- `post` is one-way: there is no reply and no error. If the plugin is not
  running, the message is dropped.

## 4. Startup: the page asks for its state

The page can load after the plugin has been running for hours, and the plugin
cannot know whether a page is open. So the page speaks first:

```text
page                               plugin
│ page loaded                      │
│ ── post({type:'page.ready'}) ──▶ │
│                                  │ reads its state
│ ◀───── post({type:'state', …}) ──│
```

In the page:

```html
<script>
  slashvibe.onMessage((message) => {
    if (message.type === 'state') render(message);
  });
  slashvibe.post({ type: 'page.ready' });
</script>
```

Messages the plugin sends before the page finished loading are not lost: the
app keeps up to 256 of them and delivers them in order once the page is ready.

## 5. Messages are yours, except the `host.` prefix

The app does not look at your messages. Agree on a shape between your page and
your plugin; a `type` field is enough:

```json
{ "type": "add", "title": "Book flights" }
```

Three message types start with `host.` and belong to the app. Do not use the
prefix, and ignore the types you do not need:

| Message | Sent to | Meaning |
|---|---|---|
| `{ "type": "host.pluginReady" }` | the page | The plugin process became ready. Sent when it (re)connects while the page is open. Ask for state again if you missed it. |
| `{ "type": "host.theme" }` | the page | The app switched between light and dark, or changed language. The variables in section 6 are already updated. |
| `{ "type": "host.overlay", "open": true }` | the app | The page opened something that covers the main area. See section 8. It never reaches the plugin. |

## 6. Colors, fonts and language

The app injects its theme as CSS variables on `:root` before your page's own
styles apply, so your first paint is already in the right colors. Use them; do
not hard-code the app's palette.

| Variable | Dark | Light | Used for |
|---|---|---|---|
| `--main` | `#111111` | `#F8F8F6` | Page background |
| `--card` | `#151515` | `#FFFFFF` | Card background |
| `--card2` | `#1A1A1A` | `#FFFFFF` | Nested card background |
| `--cardbd` | `transparent` | `#E6E6E2` | Card border |
| `--ctl` | `#242424` | `#ECECE8` | Controls: chips, input backgrounds |
| `--bd` | `#2E2E2E` | `#DADAD5` | Emphasized border, for example on hover |
| `--line` | `#2A2A2A` | `#E3E3DF` | Dividers |
| `--tx` | `#FCFCFB` | `#151515` | Primary text |
| `--tx2` | `#E8EEF1` | `#2B2B2B` | Secondary text |
| `--mut` | `#8E8E8E` | `#6B6B6B` | Muted text, captions |
| `--acc` | `#72FF47` | `#111111` | Accent for text and icons |
| `--brand` | `#72FF47` | `#3CC700` | Brand green |
| `--accfill` | `#72FF47` | `#72FF47` | Accent fill: focus rings, highlights |
| `--onacc` | `#111111` | `#111111` | Text on an accent fill |
| `--sel` | `rgba(255,255,255,.08)` | `#72FF47` | Selected state |
| `--hover` | `rgba(255,255,255,.08)` | `rgba(0,0,0,.06)` | Hover state |
| `--pop` | `#222222` | `#FFFFFF` | Panels: drawers, popovers |
| `--popbd` | `rgba(255,255,255,.08)` | `#E3E3DF` | Panel border |
| `--popline` | `rgba(255,255,255,.08)` | `#ECECE8` | Panel divider |
| `--shadow` | `0 16px 40px rgba(0,0,0,.55)` | `0 16px 40px rgba(0,0,0,.14)` | Panel shadow |
| `--scrim` | `rgba(0,0,0,.55)` | `rgba(17,17,17,.32)` | Dimming behind a dialog |
| `--warn` | `#FEE62A` | `#8A6D00` | Warning status |
| `--err` | `#FF5473` | `#C8143A` | Error status |
| `--meet` | `#4EAFFF` | `#1E6FB8` | Meeting status |

Also injected:

| What | Value |
|---|---|
| `color-scheme` | `dark` or `light`, so native controls and scrollbars match |
| `data-theme` on `<html>` | `dark` or `light`, for CSS that needs more than variables: `:root[data-theme="dark"]` |
| `lang` on `<html>` | `zh` or `en`, the app's interface language |
| Font families | `Geist` (400, 500) and `Space Grotesk` (400, 500), loaded for you |

These tables are checked against the app by a test, so they do not drift.

**Outside the app** the variables are undefined. Give `:root` fallbacks if you
want to open the page in a browser while you work on it:

```css
:root { --main: #111111; --tx: #FCFCFB; --mut: #8E8E8E; --acc: #72FF47; --card: #151515; --ctl: #242424; --font-body: Geist, -apple-system, sans-serif; --font-title: 'Space Grotesk', sans-serif; --sv-inset-x: 48px; --sv-inset-top: 100px; --sv-inset-bottom: 32px; color-scheme: dark }
```

The app does not inject `--font-body` or `--font-title`: they are a convention of
the app's own pages. Define them yourself.

## 7. Layout: the page fills the main area

Your page covers the app's whole main area, including the space behind its
header. The header is drawn on top. Three variables tell you where your content
belongs:

| Variable | Value | Meaning |
|---|---|---|
| `--sv-inset-x` | `48px` | Left and right margin |
| `--sv-inset-top` | about `100px` | Distance from the top of the page to below the header. It depends on the header's height, so use the variable. |
| `--sv-inset-bottom` | `32px` | Bottom margin |

```css
.page {
  position: absolute;
  top: var(--sv-inset-top);
  bottom: 0;
  left: 0;
  right: 0;
  overflow-y: auto;
  padding: 0 var(--sv-inset-x) var(--sv-inset-bottom);
}
```

The page is transparent: where you draw nothing, the app's background shows.

**Sizes.** The page is laid out at a design width of 1440 CSS pixels and scaled
to the window. Write sizes for a 1440-wide page; everything scales together.

## 8. Overlays: covering the header

A drawer or a dialog may want the full height of the window, header included.
Tell the app, and it lifts your page above the header:

```js
slashvibe.post({ type: 'host.overlay', open: true });   // above the header
slashvibe.post({ type: 'host.overlay', open: false });  // back under it
```

While an overlay is open, the header's button cannot be clicked. Close the
overlay when the user clicks outside it or presses Escape.

## 9. Navigation and access

| Action | Result |
|---|---|
| Load a file from the plugin directory | Allowed. The page can read nothing outside the directory. |
| Click an `http` or `https` link | Opens in the user's default browser. The page stays. |
| Any other navigation: scripts that redirect, frames that navigate, other URL schemes | Cancelled |

The page is for showing and editing what the plugin process knows. Do network
work in the plugin process and hand the results to the page, not the other way
around.

## 10. A minimal page

```html
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Notes</title>
<style>
* { box-sizing: border-box }
html, body { margin: 0; height: 100%; background: transparent; color: var(--tx); font-family: Geist, -apple-system, sans-serif }
.page { position: absolute; top: var(--sv-inset-top); bottom: 0; left: 0; right: 0; padding: 0 var(--sv-inset-x) var(--sv-inset-bottom) }
button { font: inherit; color: var(--tx); background: var(--ctl); border: 0; border-radius: 8px; padding: 8px 16px; cursor: pointer }
button:focus-visible { outline: 2px solid var(--accfill); outline-offset: 2px }
</style>
</head>
<body>
<main class="page">
  <h1 id="count">…</h1>
  <button data-change="add">Add</button>
</main>
<script src="app.js"></script>
</body>
</html>
```

```js
// app.js
const count = document.getElementById('count');

slashvibe.onMessage((message) => {
  if (message.type === 'state') count.textContent = message.count;
});

for (const button of document.querySelectorAll('button')) {
  button.addEventListener('click', () => slashvibe.post({ type: button.dataset.change }));
}

slashvibe.post({ type: 'page.ready' });
```

On the plugin side, with the Node library:

```js
sv.page.onMessage((data) => {
  if (data.type === 'page.ready') sendState();
  if (data.type === 'add') { count += 1; sendState(); }
});

function sendState() {
  sv.page.post({ type: 'state', count });
}
```
