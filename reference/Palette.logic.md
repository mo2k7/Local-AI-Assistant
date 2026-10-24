# Command palette (variant b) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "420px",
    "height": "680px"
  },
  "variant": {
    "editor": "enum",
    "options": [
      "a",
      "b",
      "c"
    ],
    "default": "a",
    "tsType": "string"
  },
  "agentState": {
    "editor": "enum",
    "options": [
      "idle",
      "running"
    ],
    "default": "idle",
    "tsType": "string"
  },
  "reduceMotion": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
  },
  "demo": {
    "editor": null,
    "tsType": "string"
  },
  "demoKey": {
    "editor": null,
    "tsType": "number"
  }
}
```

## State and static data (verbatim first lines)

```js
static P = {
static GL = { run: 'Current Task', screen: "For What's on Screen", pinned: 'Pinned', tasks: 'Recent Tasks', files: 'Recent Files', actions: 'Actions', tools: 'Tools', settings: 'Settings', ask: 'Ask the Agent' };
v = { open: true, q: '', sel: 0, stack: [], peek: false, toast: null, mode: 'direct', deep: false, think: 'Standard', model: 'Gemini 2.5 Pro', look: 'System' };
```

## Methods

`up` · `rootRef` · `inRef` · `listRef` · `componentDidMount` · `componentWillUnmount` · `componentDidUpdate` · `onMove` · `over` · `onWinKey` · `focus` · `demo` · `busy` · `flash` · `exec` · `menu` · `catalog` · `score` · `groups` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`search` · `brain` · `bolt` · `list` · `book` · `stop` · `pause` · `pencil` · `terminal` · `globe` · `finder` · `screen` · `note` · `file` · `folder` · `move` · `lock` · `check` · `x` · `plus` · `chevRight` · `chevLeft` · `sliders` · `cpu` · `shield` · `eye` · `sun` · `pointer` · `history` · `alert`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    search: [['circle', { cx: 11, cy: 11, r: 7.5 }], ['path', { d: 'm20.5 20.5-4.2-4.2' }]],
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    bolt: [['path', { d: 'M13 2 3 14h9l-1 8 10-12h-9l1-8z' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11' }], ['circle', { cx: 4.5, cy: 6, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 12, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 18, r: 1, fill: 'currentColor' }]],
    book: [['path', { d: 'M4 19.5A2.5 2.5 0 0 1 6.5 17H20V3H6.5A2.5 2.5 0 0 0 4 5.5z' }], ['path', { d: 'M4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    pause: [['rect', { x: 6, y: 5, width: 4, height: 14, rx: 1 }], ['rect', { x: 14, y: 5, width: 4, height: 14, rx: 1 }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    terminal: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
    globe: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20M2 12h20' }]],
    finder: [['rect', { x: 3, y: 3, width: 18, height: 18, rx: 4 }], ['path', { d: 'M12 3v8.5c0 1-.6 2-1.5 2.5M8 9v1M16 9v1M8 16c2.4 1.5 5.6 1.5 8 0' }]],
    screen: [['rect', { x: 2, y: 3, width: 20, height: 14, rx: 2 }], ['path', { d: 'M8 21h8M12 17v4' }]],
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    file: [['path', { d: 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z' }], ['path', { d: 'M14 2v4a2 2 0 0 0 2 2h4' }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }]],
    move: [['path', { d: 'M2 9V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H20a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-1' }], ['path', { d: 'M2 13h10M9 16l3-3-3-3' }]],
    lock: [['rect', { x: 4, y: 11, width: 16, height: 10, rx: 2 }], ['path', { d: 'M8 11V7a4 4 0 0 1 8 0v4' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    plus: [['path', { d: 'M5 12h14M12 5v14' }]],
    chevRight: [['path', { d: 'm9 18 6-6-6-6' }]],
    chevLeft: [['path', { d: 'm15 18-6-6 6-6' }]],
    sliders: [['path', { d: 'M20 7h-9M14 17H4' }], ['circle', { cx: 17, cy: 17, r: 3 }], ['circle', { cx: 7, cy: 7, r: 3 }]],
    cpu: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2 }], ['rect', { x: 9, y: 9, width: 6, height: 6, rx: 1 }], ['path', { d: 'M15 2v2M15 20v2M2 15h2M2 9h2M20 15h2M20 9h2M9 2v2M9 20v2' }]],
    shield: [['path', { d: 'M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z' }]],
    eye: [['path', { d: 'M2.06 12.35a1 1 0 0 1 0-.7 10.75 10.75 0 0 1 19.88 0 1 1 0 0 1 0 .7 10.75 10.75 0 0 1-19.88 0' }], ['circle', { cx: 12, cy: 12, r: 3 }]],
    sun: [['circle', { cx: 12, cy: 12, r: 4 }], ['path', { d: 'M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41' }]],
    pointer: [['path', { d: 'M4.04 4.65a.5.5 0 0 1 .61-.61l15.5 5.5a.5.5 0 0 1 .06.92l-6.4 2.94a1 1 0 0 0-.48.48l-2.94 6.4a.5.5 0 0 1-.92-.06z' }]],
    history: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M12 7v5l3 2' }]],
    alert: [['path', { d: 'm21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
  };
  static GL = { run: 'Current Task', screen: "For What's on Screen", pinned: 'Pinned', tasks: 'Recent Tasks', files: 'Recent Files', actions: 'Actions', tools: 'Tools', settings: 'Settings', ask: 'Ask the Agent' };

  v = { open: true, q: '', sel: 0, stack: [], peek: false, toast: null, mode: 'direct', deep: false, think: 'Standard', model: 'Gemini 2.5 Pro', look: 'System' };
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  inRef = (el) => { this.inp = el; };
  listRef = (el) => { this.list = el; };

  componentDidMount() {
    this.dk = this.props.demoKey; this.mx = -1; this.my = -1;
    window.addEventListener('mousemove', this.onMove); window.addEventListener('keydown', this.onWinKey, true);
    this.demo(this.props.demo || 'default', false);
  }
  componentWillUnmount() { window.removeEventListener('mousemove', this.onMove); window.removeEventListener('keydown', this.onWinKey, true); clearTimeout(this.tt); }
  componentDidUpdate() {
    if (this.props.demoKey !== this.dk) { this.dk = this.props.demoKey; this.demo(this.props.demo || 'default', false); }
    if (this.needScroll && this.list) {
      this.needScroll = false;
      const row = this.list.querySelector(`[data-pi="${this.v.sel}"]`);
      if (row) { const L = this.list, top = row.offsetTop - L.offsetTop, b = top + row.offsetHeight; if (top < L.scrollTop + 24) L.scrollTop = Math.max(0, top - 28); else if (b > L.scrollTop + L.clientHeight) L.scrollTop = b - L.clientHeight + 6; }
    }
  }
  onMove = (e) => { this.mx = e.clientX; this.my = e.clientY; };
  over() { if (!this.root) return false; const r = this.root.getBoundingClientRect(); return this.mx >= r.left && this.mx <= r.right && this.my >= r.top && this.my <= r.bottom; }
  onWinKey = (e) => {
    if ((e.metaKey || e.ctrlKey) && (e.key === 'k' || e.key === 'K') && this.over()) {
      e.preventDefault(); e.stopPropagation();
      if (this.v.open) this.up({ open: false }); else { this.up({ open: true, q: '', sel: 0, stack: [] }); this.focus(); }
    }
  };
  focus() { setTimeout(() => { if (this.inp) this.inp.focus(); }, 30); }
  demo(n, focus) {
    const b = { open: true, q: '', sel: 0, stack: [], peek: false, toast: null };
    if (n === 'command') b.q = 'deep';
    if (n === 'sentence') b.q = 'find my tax return from last year';
    if (n === 'drill') { b.stack = ['think']; b.sel = 1; }
    if (n === 'closed') b.open = false;
    if (n === 'file') { b.q = 'syll'; b.peek = true; }
    if (n === 'task') { b.sel = this.props.agentState === 'running' ? 10 : 7; b.peek = true; }
    this.up(b); this.needScroll = true;
    if (focus) this.focus();
  }
  busy() { return this.props.agentState === 'running'; }
  flash(text) {
    this.up({ open: false, q: '', stack: [], sel: 0, toast: { text, k: Date.now() } });
    clearTimeout(this.tt); this.tt = setTimeout(() => this.up({ toast: null }), 2300);
  }
  exec(it, alt) {
    if (!it) return;
    const fn = alt ? (it.alt && it.alt.run) : it.run; if (!fn) return;
    const r = fn() || {};
    if (r.drill) { const m = this.menu(r.drill), ci = Math.max(0, m.items.findIndex(x => x.cur)); this.up({ stack: [...this.v.stack, r.drill], q: '', sel: ci }); this.focus(); return; }
    if (r.toast) this.flash(r.toast);
  }

  menu(key) {
    const v = this.v, cur = (x) => x;
    const mk = (title, val, setKey, opts) => ({ title, items: opts.map(([label, icon, tone, sub, kbd]) => ({ id: 'o-' + label, icon, tone, title: label, sub, kbd: kbd || '', cur: val === label, verb: 'Choose',
      run: () => { this.v[setKey] = label; return { toast: `${title}: ${label}` + (setKey === 'mode' && this.busy() ? ' · from your next message' : '') }; },
      pv: { title: label, sub: title, desc: sub, facts: [['Current', val === label ? 'Yes' : val]] } })) });
    if (key === 'mode') {
      const M = { Direct: 'direct', Plan: 'plan', Teacher: 'teacher' }, now = Object.keys(M).find(k => M[k] === v.mode);
      const m = mk('Mode', now, 'mode', [['Direct', 'bolt', 'var(--primary-blue)', 'Just do it. Risky steps still ask you first.', '⌘1'], ['Plan', 'list', 'var(--status-tool-call)', 'Clarify, look around, propose a plan, then apply it after you approve.', '⌘2'], ['Teacher', 'book', 'var(--status-streaming)', 'Explains each step as it goes.', '⌘3']]);
      m.items.forEach(it => { const lab = it.title; it.run = () => { this.v.mode = M[lab]; return { toast: 'Mode: ' + lab + (this.busy() ? ' · from your next message' : '') }; }; });
      return m;
    }
    if (key === 'think') return mk('Thinking Level', v.think, 'think', [['Low', 'sliders', null, 'Fastest replies. Fine for simple file tasks.'], ['Standard', 'sliders', null, 'The default balance of speed and care.'], ['High', 'sliders', null, 'Slower and more careful. Deep Think uses this level.']]);
    if (key === 'model') return mk('Model', v.model, 'model', [['Gemini 2.5 Pro', 'cpu', null, 'Best for multi-step tasks and planning.'], ['Gemini 2.5 Flash', 'cpu', null, 'Faster and cheaper. Weaker at long plans.']]);
    if (key === 'look') return mk('Appearance', v.look, 'look', [['System', 'sun', null, 'Follows macOS.'], ['Light', 'sun', null, 'Always light.'], ['Dark', 'sun', null, 'Always dark.']]);
  }

  catalog() {
    const v = this.v, busy = this.busy(), T = (t) => () => ({ toast: t });
    const modeMeta = { direct: ['Direct', 'bolt', 'var(--primary-blue)'], plan: ['Plan', 'list', 'var(--status-tool-call)'], teacher: ['Teacher', 'book', 'var(--status-streaming)'] }[v.mode];
    const ok = 'var(--success)', bad = 'var(--danger)';
    const A = [];
    const add = (g, it) => A.push({ g, ...it });
    if (busy) {
      add('run', { id: 'stop', icon: 'stop', tone: 'var(--fg-1)', title: 'Stop Task', sub: 'Cancels du -sh · nothing on disk has changed', kbd: '⌘.', verb: 'Stop', kw: 'cancel halt kill', run: T('Stop sent · the current step is cancelled'),
        pv: { sub: 'Clean up Downloads · running for 7.2s', mono: '$ du -sh ~/Downloads/* | sort -rh | head -5\n3.2G  Xcode_26.0.1.xip\n1.1G  Docker.dmg', desc: 'Cancels the running command. It only reads sizes, so nothing on disk has changed. Finished steps stay on the timeline.', facts: [['Step', 'Running command'], ['Elapsed', '7.2s'], ['Changed so far', 'Nothing']] } });
      add('run', { id: 'pause', icon: 'pause', title: 'Pause After This Step', sub: 'Lets du -sh finish, then waits for you', kbd: '⌘⇧P', verb: 'Pause', kw: 'hold wait', run: T('Pauses after du -sh finishes'),
        pv: { desc: 'The current command finishes. The agent then waits before its next step. Resume from the timeline or from here.', facts: [['Next step', 'Check which files are open'], ['Resume', '⌘⇧P again']] } });
      add('run', { id: 'correct', icon: 'pencil', tone: 'var(--primary-blue)', title: 'Send a Correction…', sub: 'Type in the field · applies from the next step', verb: 'Write', kw: 'steer change tell', run: T('Type your correction in the field below'),
        pv: { desc: 'Your words land on the timeline as a You step. The agent reads them before its next step and says what it changed.', quote: 'Skip the installers and keep anything from this week.' } });
    }
    add('screen', { id: 'sum', icon: 'globe', tone: 'var(--primary-blue)', title: 'Summarize This Page', sub: 'Safari · Swift Concurrency | Apple Developer', verb: 'Ask', alt: { label: 'Ask in Teacher', run: T('New task in Teacher: Summarize this page') }, kw: 'safari web read tldr', run: T(busy ? 'Queued after the current task' : 'New task: Summarize this page'),
      pv: { facts: [['Page', 'Swift Concurrency | Apple Developer'], ['URL', 'developer.apple.com/documentation/swift/concurrency', 1], ['Reads', 'Page text only, no screenshot'], ['Mode', modeMeta[0] + ' · Deep Think ' + (v.deep ? 'on' : 'off')]], note: ['shield', 'Starts a new task. Reading a page never needs approval.'] } });
    add('screen', { id: 'sel', icon: 'finder', tone: 'var(--primary-blue)', title: 'Attach Finder Selection', sub: '3 files in ~/Documents/School/Physics', kbd: '⌘⇧F', verb: 'Attach', kw: 'files selected add', run: T('Attached 3 files to your next message'),
      pv: { listTitle: 'Selected in Finder', list: [['file', 'Syllabus-PHYS210.pdf', '412 KB'], ['file', 'Week 6 – Thermodynamics.key', '18.4 MB'], ['file', 'Lab notes.md', '6 KB']], note: ['lock', 'Attached files are read only when the agent needs them.'] } });
    add('screen', { id: 'scr', icon: 'screen', title: 'Read My Screen', sub: 'Front window only · Safari', kbd: '⌘⇧S', verb: 'Capture', kw: 'screenshot ocr capture', run: T('Screen attached to your next message'),
      pv: { facts: [['Captures', 'Safari, front window'], ['How', 'Screenshot and text recognition, on this Mac'], ['Permission', 'Screen Recording · granted']], note: ['lock', 'The capture is attached to your next message. It is never sent on its own.'] } });
    add('pinned', { id: 'mode', icon: modeMeta[1], tone: modeMeta[2], title: 'Switch Mode…', sub: modeMeta[0] + ' now' + (busy ? ' · applies to your next message' : ''), kbd: '⌘1–3', drill: 'mode', verb: 'Choose', kw: 'direct plan teacher', run: () => ({ drill: 'mode' }), pv: { opts: 'mode' } });
    add('pinned', { id: 'deep', icon: 'brain', tone: 'var(--info)', title: 'Deep Think', sub: v.deep ? 'On · stays on until you turn it off' : 'Off', kbd: '⌘⇧D', chip: v.deep ? ['On', 'var(--info)'] : null, verb: v.deep ? 'Turn Off' : 'Turn On', kw: 'reasoning slow careful think', run: () => { this.v.deep = !this.v.deep; return { toast: 'Deep Think ' + (this.v.deep ? 'on until you turn it off' : 'off') }; },
      pv: { desc: 'Thinks longer before acting. Every message uses the High thinking level until you turn it off.', facts: [['Now', v.deep ? 'On' : 'Off'], ['Applies to', 'Every message'], ['Also', '/deep in the field', 1]] } });
    add('pinned', { id: 'note', icon: 'note', title: 'New Note from Reply', sub: 'Saves the last answer to Notes', kbd: '⌘⇧N', verb: 'Save', kw: 'save summary', run: T('Saved to Notes · "Downloads cleanup"'),
      pv: { quote: 'Done. All 38 files are in Archive/2026-10, and Downloads went from 9.4 GB to 3.3 GB.', facts: [['Note title', 'Downloads cleanup'], ['Tags', 'files, cleanup']] } });
    add('pinned', { id: 'term', icon: 'terminal', title: 'Open Terminal Panel', sub: busy ? '1 command running' : '12 commands today · last exit 0', kbd: '⌘J', verb: 'Open', kw: 'shell console commands history', run: T('Terminal panel opened'),
      pv: { mono: busy ? '$ du -sh ~/Downloads/* | sort -rh | head -5\n3.2G  Xcode_26.0.1.xip' : '$ du -sh ~/Downloads/* | sort -rh | head -5\n…5 lines · exit 0 · 2.4s', desc: 'Every command the agent runs, live, with exit status and duration. History is collapsed by default.' } });
    add('tasks', { id: 't1', icon: 'check', tone: ok, title: 'Clean up Downloads', sub: 'Direct · Today 9:41', chip: busy ? ['Running', 'var(--status-tool-call)'] : ['Done', ok], verb: 'Open', alt: { label: 'Run Again', run: T('New task: Clean up Downloads') }, kw: 'archive files', run: T('Opened receipt · Clean up Downloads'),
      pv: { facts: [['Mode', 'Direct'], ['Took', '13.8s · 6 steps'], ['Changed', '38 files moved to Archive/2026-10']], listTitle: 'Steps', list: [['search', 'Searched ~/Downloads', '1.6s'], ['terminal', 'Ran du -sh … | head -5', '2.4s'], ['lock', 'Checked open files', '1.0s'], ['check', 'Approved once', '0:06', ok], ['move', 'Moved 38 files', '2.4s']], note: ['alert', 'Not verified: Q3-Board-Deck.key was open in Keynote, so its checksum was not compared.', 'var(--warning)'] } });
    add('tasks', { id: 't2', icon: 'check', tone: ok, title: 'Study guide from Week 6 slides', sub: 'Teacher · Yesterday', chip: ['Done', ok], verb: 'Open', alt: { label: 'Run Again', run: T('New task: Study guide from Week 6 slides') }, kw: 'physics thermodynamics flashcards midterm', run: T('Opened receipt · Study guide'),
      pv: { facts: [['Mode', 'Teacher'], ['Took', '1:12 · 9 steps'], ['Made', 'Note: Thermodynamics study guide, 2 pages and 24 flashcards']], listTitle: 'Steps', list: [['search', 'Found 3 decks in School/Physics', '0.9s'], ['file', 'Read Week 6 – Thermodynamics.key', '6.1s'], ['note', 'Wrote the study guide', '38s'], ['note', 'Made 24 flashcards', '21s']] } });
    add('tasks', { id: 't3', icon: 'x', tone: bad, title: 'Run tests in ~/Code/ledger', sub: 'Direct · Monday', chip: ['Failed', bad], verb: 'Open', alt: { label: 'Run Again', run: T('New task: Run tests in ~/Code/ledger') }, kw: 'swift test code', run: T('Opened receipt · Run tests'),
      pv: { facts: [['Took', '41.0s · 4 steps'], ['Result', '2 of 118 tests failed'], ['Changed', 'Nothing']], mono: '$ swift test\n✗ testCurrencyRounding\n✗ testImportCSVWithBOM\nExecuted 118 tests, with 2 failures' } });
    const file = (id, title, where, thumb, facts, desc) => add('files', { id, icon: 'file', tone: 'var(--primary-blue)', title, sub: where, verb: 'Attach', alt: { label: 'Open in Viewer', run: T('Opened ' + title + ' in the viewer') }, kw: 'document', run: T('Attached ' + title), pv: { thumb, facts: facts.concat([['Where', where, 1]]), desc } });
    file('f1', 'Week 6 – Thermodynamics.key', '~/Documents/School/Physics', 'KEY · 24 slides', [['Kind', 'Keynote presentation'], ['Size', '18.4 MB'], ['Modified', 'Oct 15, 2026']]);
    file('f2', 'Syllabus-PHYS210.pdf', '~/Documents/School/Physics', 'PDF · 6 pages', [['Kind', 'PDF document'], ['Size', '412 KB'], ['Modified', 'Sep 2, 2026']], 'PHYS 210 · Thermal Physics. Midterm on Nov 4 covers chapters 1 to 6.');
    file('f3', 'tax-2025-final.pdf', '~/Documents/Taxes', 'PDF · 14 pages', [['Kind', 'PDF document'], ['Size', '2.1 MB'], ['Modified', 'Apr 9, 2026']]);
    const act = (id, icon, title, sub, kbd, kw, toast, desc) => add('actions', { id, icon, title, sub, kbd, verb: 'Run', kw, run: T(toast), pv: { desc } });
    act('new', 'plus', 'New Session', 'Starts empty · this one is kept', '⌘N', 'chat start fresh', 'New session started', 'Opens an empty timeline. This session stays in your history with its receipts.');
    act('sw', 'history', 'Switch Session…', '14 sessions', '⌘⇧O', 'history open recent', 'Session list opened', 'Every session with its title, mode and last activity.');
    act('notes', 'note', 'Open Notes Panel', '23 notes · 4 pinned', '⌘⌥N', 'study flashcards guides', 'Notes panel opened', 'Summaries, study guides, tables, flashcards and cheat sheets the agent made.');
    act('audit', 'eye', 'Show Audit Log', 'Every action, approval and change', '⌘⌥L', 'log history privacy record', 'Audit log opened', 'A local record of every tool call, approval, denial and file change, with timestamps.');
    act('clear', 'x', 'Clear Messages', 'Clears this timeline · receipts are kept', '', 'reset delete chat', 'Messages cleared · receipts kept', 'Removes the conversation from this session. Receipts and the audit log are not affected.');
    const tool = (id, icon, title, sub, facts, kw) => add('tools', { id, icon, title, sub, verb: 'Permissions', kw, run: T('Opens Settings › Tool Permissions › ' + title), pv: { facts, desc: 'You don’t need to choose a tool. Describe the task and the agent picks one.' } });
    tool('tf', 'folder', 'Files', 'Find, read, inspect, propose changes, apply', [['Writes to', '4 granted folders'], ['Asks before', 'Move, rename, copy, delete'], ['Deletes', 'To Trash only']], 'find read move rename');
    tool('ts', 'terminal', 'Shell', 'Run terminal commands', [['Asks', 'Outside allowed folders'], ['Network', 'Asks first'], ['sudo', 'Touch ID every time']], 'terminal command bash zsh');
    tool('tw', 'globe', 'Web', 'Search and read pages', [['Asks', 'Never, for reading'], ['Search', 'Google']], 'browse internet search');
    tool('tr', 'screen', 'Read Screen', 'Screenshot and text recognition', [['Permission', 'Screen Recording · granted'], ['Scope', 'Front window by default']], 'screenshot ocr');
    tool('tn', 'note', 'Notes', 'Summaries, guides, flashcards, tables', [['Stored', 'On this Mac'], ['Notes', '23']], 'study');
    tool('tc', 'pointer', 'Computer Use', 'Operates other apps with its own cursor', [['Asks', 'Before each new app'], ['You take over', 'Any key or mouse move'], ['Permission', 'Accessibility · granted']], 'click type automate cursor apps');
    const set = (id, icon, title, sub, facts, kw, drill) => add('settings', { id, icon, title, sub, verb: drill ? 'Choose' : 'Open', drill, kw, run: drill ? () => ({ drill }) : T('Opens Settings › ' + title), pv: drill ? { opts: drill } : { facts, desc: 'Opens in Settings.' } });
    set('sm', 'cpu', 'Model', v.model, null, 'gemini llm ai', 'model');
    set('st', 'sliders', 'Thinking Level', v.think, null, 'reasoning effort', 'think');
    set('sf', 'folder', 'Granted Folders', '4 folders · Downloads, Documents, Desktop, Code', [['Folders', '~/Downloads, ~/Documents, ~/Desktop, ~/Code', 1], ['Read only', '~/Pictures']], 'access permission write');
    set('sp', 'shield', 'Tool Permissions', '6 Always Allow rules · revocable', [['Rules', '6 Always Allow'], ['Newest', 'Move within ~/Downloads · Today']], 'always allow rules revoke');
    set('ss', 'terminal', 'Shell Rules', 'Allowed folders · network · sudo with Touch ID', [['Allowed folders', '~/Code, ~/Downloads', 1], ['Network', 'Asks first'], ['sudo', 'Touch ID']], 'sudo terminal network');
    set('sv', 'eye', 'Privacy and Audit Log', 'Kept 90 days on this Mac', [['Audit log', 'Kept 90 days'], ['Stored', 'On this Mac only']], 'data log retention');
    set('sa', 'sun', 'Appearance', v.look, null, 'dark light theme', 'look');
    return A;
  }
  score(it, w) {
    const t = it.title.toLowerCase(), k = (it.kw || '').toLowerCase(), s = (it.sub || '').toLowerCase();
    if (t.startsWith(w)) return 100;
    if (t.split(/[\s–\-\/.…]+/).some(x => x.startsWith(w))) return 80;
    if (t.includes(w)) return 60;
    if (k.split(' ').some(x => x.startsWith(w))) return 45;
    if (s.includes(w)) return 25;
    return 0;
  }
  groups() {
    const v = this.v, busy = this.busy(), q = v.q.trim().toLowerCase();
    if (v.stack.length) { const m = this.menu(v.stack[v.stack.length - 1]); return [{ g: 'menu', label: m.title, note: '', items: m.items }]; }
    const all = this.catalog();
    if (!q) {
      const order = busy ? ['run', 'screen', 'pinned', 'tasks', 'files'] : ['screen', 'pinned', 'tasks', 'files'];
      return order.map(g => ({ g, label: Component.GL[g], note: g === 'run' ? 'Clean up Downloads · 7.2s' : g === 'screen' ? 'Safari · Finder' : '', items: all.filter(x => x.g === g) }));
    }
    const words = q.split(/\s+/).filter(Boolean);
    let scored = all.map(it => ({ it, s: Math.min(...words.map(w => this.score(it, w))) })).filter(x => x.s > 0);
    const best = scored.reduce((m, x) => Math.max(m, x.s), 0);
    const sentence = words.length >= 3 || (words.length >= 2 && best < 80);
    if (sentence) {
      const STOP = ['the', 'and', 'for', 'from', 'with', 'my', 'last', 'this', 'that', 'find', 'make', 'all', 'into', 'out', 'year', 'week', 'what', 'how', 'can', 'you', 'please'];
      const key = words.filter(w => w.length >= 3 && !STOP.includes(w));
      scored = all.map(it => ({ it, s: key.length ? Math.max(...key.map(w => this.score(it, w))) * 0.5 : 0 })).filter(x => x.s >= 20);
    }
    const order = ['run', 'actions', 'pinned', 'screen', 'settings', 'tools', 'tasks', 'files'];
    const G = order.map(g => { const xs = scored.filter(x => x.it.g === g).sort((a, b) => b.s - a.s); return { g, label: Component.GL[g], note: '', best: xs.length ? xs[0].s : 0, items: xs.slice(0, 4).map(x => x.it) }; }).filter(x => x.items.length).sort((a, b) => b.best - a.best);
    const raw = v.q.trim();
    const ask = { g: 'ask', label: Component.GL.ask, note: scored.length ? '' : 'No commands match', items: [{ id: 'ask', icon: 'brain', tone: 'var(--primary-blue)', title: '“' + raw + '”', sub: busy ? 'Send as a correction to the current task' : 'New task · ' + ({ direct: 'Direct', plan: 'Plan', teacher: 'Teacher' }[v.mode]) + (v.deep ? ' · Deep Think' : ''), verb: busy ? 'Send Correction' : 'Ask',
      alt: { label: busy ? 'Queue as New Task' : 'Ask in Plan', run: () => ({ toast: busy ? 'Queued after the current task' : 'New task in Plan: ' + raw }) },
      run: () => ({ toast: busy ? 'Correction sent · applies from the next step' : 'New task: ' + raw }),
      pv: { title: 'Ask the Agent', sub: busy ? 'Sends as a correction to: Clean up Downloads' : 'Starts a new task', quote: raw, facts: busy ? [['Applies', 'From the next step'], ['Shows as', 'A You step on the timeline']] : [['Mode', { direct: 'Direct', plan: 'Plan', teacher: 'Teacher' }[v.mode]], ['Deep Think', v.deep ? 'On' : 'Off'], ['Context', 'None attached']], note: ['shield', 'Anything risky still stops and asks you first.'] } }] };
    return sentence ? [ask, ...G] : [...G, ask];
  }

  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const v = this.v, variant = this.props.variant || 'a', isA = variant === 'a', isB = variant === 'b', isC = variant === 'c';
    const rm = !!this.props.reduceMotion;
    const mk = (sz, sw) => Object.fromEntries(Object.keys(Component.P).map(k => [k, this.ic(k, sz, sw)]));
    const s = mk(12, 2.2), xs = mk(10, 2.4), l = mk(16, 1.9);
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = (c) => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const G = this.groups();
    const flat = []; G.forEach(g => g.items.forEach(it => flat.push(it)));
    const sel = Math.min(v.sel, Math.max(0, flat.length - 1));
    const curIt = flat[sel];

    const peek = isC && v.peek;
    const narrow = isC && peek;
    const g = isA ? { l: '-120px', t: '56px', w: '660px', h: '480px', lw: '286px', div: '0.5px solid var(--glass-stroke)' }
      : isB ? { l: '10px', t: '52px', w: '400px', h: '560px', lw: '100%', div: 'none' }
      : { l: '10px', t: '52px', w: '400px', h: '600px', lw: peek ? '156px' : '100%', div: peek ? '0.5px solid var(--glass-stroke)' : 'none' };
    g.tr = rm ? 'none' : 'width 250ms cubic-bezier(0.33,1,0.68,1)';
    const pg = isA ? { l: (-120 + 287) + 'px', t: '105px', w: (660 - 287) + 'px', h: (480 - 49 - 33) + 'px', mh: 'none', r: '0', bg: 'transparent', bd: 'none', sh: 'none', bf: 'none' }
      : isB ? { l: '432px', t: '52px', w: '318px', h: 'auto', mh: '560px', r: '12px', bg: 'var(--input-bg)', bd: '0.5px solid var(--depth-floating-stroke)', sh: 'var(--depth-floating-shadow), 0 24px 48px rgba(0,0,0,.12)', bf: 'blur(24px) saturate(180%)' }
      : { l: (10 + 157) + 'px', t: '101px', w: (400 - 157) + 'px', h: (600 - 49 - 33) + 'px', mh: 'none', r: '0', bg: 'transparent', bd: 'none', sh: 'none', bf: 'none' };

    let i = 0; const rows = [];
    G.forEach(grp => {
      rows.push({ isHead: true, isItem: false, label: grp.label, note: narrow ? '' : grp.note });
      grp.items.forEach(it => {
        const k = i++, on = k === sel;
        rows.push({ isHead: false, isItem: true, i: k, on: on ? 'true' : 'false', title: it.title, sub: it.sub, showSub: !narrow && !!it.sub, mh: narrow ? '32px' : '42px',
          iconEl: this.ic(it.icon, 13, 1.9), tileBg: it.tone ? tint(it.tone, 13) : 'color-mix(in srgb, var(--fg-1) 6%, transparent)', tileFg: it.tone ? ink(it.tone) : 'var(--fg-2)',
          bg: on ? tint('var(--primary-blue)', 14) : 'transparent',
          hasCheck: !!it.cur, hasChip: !!it.chip && !narrow, chip: it.chip ? it.chip[0] : '', chipBg: it.chip ? tint(it.chip[1], 14) : '', chipFg: it.chip ? ink(it.chip[1]) : '',
          hasKbd: !!it.kbd && !narrow && !it.chip, kbd: it.kbd, hasDrill: !!it.drill && !narrow,
          hover: () => { if (this.v.sel !== k) this.up({ sel: k }); }, run: () => { this.up({ sel: k }); this.exec(it, false); } });
      });
    });

    let pv = { title: '' };
    if (curIt) {
      const P = curIt.pv || {};
      let opts = [];
      if (P.opts) { const m = this.menu(P.opts); opts = m.items.map(o => ({ label: o.title, kbd: o.kbd, mark: o.cur ? this.ic('check', 12, 2.4) : null, bg: o.cur ? tint('var(--primary-blue)', 8) : 'transparent' })); }
      const btns = [{ label: curIt.verb || 'Open', kbd: '⏎', primary: true, run: () => this.exec(curIt, false) }];
      if (curIt.alt) btns.push({ label: curIt.alt.label, kbd: '⌘⏎', run: () => this.exec(curIt, true) });
      pv = {
        title: P.title || curIt.title, sub: P.sub || curIt.sub, iconEl: this.ic(curIt.icon, 16, 1.8),
        tileBg: curIt.tone ? tint(curIt.tone, 13) : 'color-mix(in srgb, var(--fg-1) 6%, transparent)', tileFg: curIt.tone ? ink(curIt.tone) : 'var(--fg-2)',
        hasChip: !!curIt.chip, chip: curIt.chip ? curIt.chip[0] : '', chipBg: curIt.chip ? tint(curIt.chip[1], 14) : '', chipFg: curIt.chip ? ink(curIt.chip[1]) : '',
        hasThumb: !!P.thumb, thumb: P.thumb, hasQuote: !!P.quote, quote: P.quote, hasDesc: !!P.desc, desc: P.desc,
        hasOpts: opts.length > 0, opts,
        hasFacts: !!(P.facts && P.facts.length), facts: (P.facts || []).map(f => ({ k: f[0], v: f[1], ff: f[2] ? 'var(--font-mono)' : 'inherit', fs: f[2] ? '11.5px' : 'inherit' })),
        hasList: !!P.list, listTitle: P.listTitle || '', list: (P.list || []).map(x => ({ iconEl: this.ic(x[0], 11, 2), text: x[1], meta: x[2] || '', tone: x[3] || 'var(--fg-2)' })),
        hasMono: !!P.mono, mono: P.mono,
        hasNote: !!P.note, note: P.note ? P.note[1] : '', noteIcon: P.note ? this.ic(P.note[0], 12, 2) : null, noteTone: P.note && P.note[2] ? P.note[2] : 'var(--fg-2)',
        hasBtns: true, btns: btns.map(b => ({ ...b, bg: b.primary ? 'var(--primary-blue)' : 'color-mix(in srgb, var(--fg-1) 7%, transparent)', fg: b.primary ? '#fff' : 'var(--fg-1)', bd: b.primary ? 'none' : '0.5px solid var(--glass-stroke)' })),
      };
    }

    const onKey = (e) => {
      const n = flat.length, cur = Math.min(this.v.sel, n - 1);
      if (e.key === 'ArrowDown') { e.preventDefault(); this.needScroll = true; this.up({ sel: (cur + 1) % Math.max(1, n) }); return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); this.needScroll = true; this.up({ sel: (cur - 1 + n) % Math.max(1, n) }); return; }
      if (e.key === 'Enter') { e.preventDefault(); this.exec(flat[cur], e.metaKey || e.ctrlKey); return; }
      if (e.key === 'Escape') { e.preventDefault(); if (this.v.stack.length) this.up({ stack: this.v.stack.slice(0, -1), sel: 0 }); else if (this.v.q) this.up({ q: '', sel: 0 }); else this.up({ open: false }); return; }
      if (e.key === 'Backspace' && !this.v.q && this.v.stack.length) { e.preventDefault(); this.up({ stack: this.v.stack.slice(0, -1), sel: 0 }); return; }
      if (isC && e.key === 'ArrowRight' && e.target.selectionStart === this.v.q.length) { e.preventDefault(); this.up({ peek: true }); return; }
      if (isC && e.key === 'ArrowLeft' && e.target.selectionStart === 0 && this.v.peek) { e.preventDefault(); this.up({ peek: false }); return; }
    };

    const top = v.stack.length ? this.menu(v.stack[v.stack.length - 1]).title : '';
    return {
      s, xs, l, isC, rootRef: this.rootRef, inRef: this.inRef, listRef: this.listRef,
      open: v.open, close: () => this.up({ open: false }),
      fade: rm ? 'none' : 'plFade 150ms ease-out', pop: rm ? 'none' : 'plIn 180ms cubic-bezier(0.2,0.8,0.2,1)',
      toast: v.toast ? { show: true, text: v.toast.text, anim: rm ? 'none' : 'plToast 2.3s ease forwards' } : { show: false },
      g, pg, rows, pv, pvShow: v.open && !!curIt && (isA || isB || peek),
      crumb: { show: !!top, text: top },
      q: v.q, onQ: (e) => this.up({ q: e.target.value, sel: 0 }), onKey,
      placeholder: top ? 'Filter ' + top.toLowerCase() + '…' : (this.busy() ? 'Search, or type a correction…' : 'Search actions, tasks and files, or ask…'),
      escLabel: top ? 'esc Back' : 'esc',
      back: () => this.up({ stack: this.v.stack.slice(0, -1), sel: 0 }),
      verb: curIt ? curIt.verb || 'Open' : 'Open', hasAlt: !!(curIt && curIt.alt), altVerb: curIt && curIt.alt ? curIt.alt.label : '',
      togglePeek: () => this.up({ peek: !this.v.peek }), peekBg: v.peek ? tint('var(--primary-blue)', 14) : 'transparent',
    };
  }
}
```
