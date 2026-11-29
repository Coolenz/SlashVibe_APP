'use strict';
const sv = require('slashvibe');

// A counter with one source of truth: this process. The device shows a component
// tree and the app shows page/index.html; both send their changes here.

const STEPS = [1, 5, 10];
let state = null;
let step = 0;

const count = () => Number(state.get('count')) || 0;

function render() {
  sv.device.render({
    type: 'stack',
    axis: 'vertical',
    spacing: 16,
    children: [
      { type: 'text', text: sv.config.get('counter.title') ?? 'Counter', style: 'caption' },
      { type: 'text', text: String(count()), style: 'title', tone: sv.config.get('counter.tone') ?? 'normal' },
      { type: 'list', selected: step, items: STEPS.map((value) => ({ title: `Step ${value}` })) },
      {
        type: 'hints',
        items: [
          { key: 'KEY1', label: 'Add' },
          { key: 'KEY2', label: 'Subtract' },
        ],
      },
    ],
  });
  sv.sidebar.setBadge(sv.config.get('counter.badge') ? String(count()) : null);
}

function postState() {
  sv.page.post({ type: 'state', count: count(), step: STEPS[step] });
}

function change(by) {
  state.set('count', count() + by);
  render();
  postState();
}

module.exports = {
  activate(context) {
    state = context.state;

    // Joystick up and down move the selection of the first list in the tree.
    sv.device.onSelect((index) => {
      step = index;
      render();
      postState();
    });
    sv.device.onKey((click) => {
      if (click.key === 'KEY1') change(STEPS[step]);
      else if (click.key === 'KEY2') change(-STEPS[step]);
    });

    // The page asks for the current value when it loads.
    sv.page.onMessage((data) => {
      if (data.type === 'page.ready') postState();
      else if (data.type === 'add') change(STEPS[step]);
      else if (data.type === 'subtract') change(-STEPS[step]);
      else if (data.type === 'reset') change(-count());
    });

    // The app writes config changes to the file without restarting the plugin.
    sv.config.onChange(render);

    render();
  },

  async deactivate() {
    // Close files and stop child processes here. The app sends SIGTERM after 2 seconds.
  },
};
