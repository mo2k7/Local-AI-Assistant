# Input area — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "420px",
    "height": "140px"
  },
  "agentState": {
    "editor": "enum",
    "options": [
      "idle",
      "running",
      "waiting",
      "done",
      "error"
    ],
    "default": "idle",
    "tsType": "string"
  },
  "reduceMotion": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
  },
  "lastMsg": {
    "editor": "text",
    "default": "",
    "tsType": "string"
  },
  "ghostText": {
    "editor": null,
    "tsType": "string"
  },
  "onSend": {
    "editor": null,
    "tsType": "(m: object) =&gt; void"
  },
  "onCorrection": {
    "editor": null,
    "tsType": "(t: string) =&gt; void"
  },
  "onStop": {
    "editor": null,
    "tsType": "() =&gt; void"
  }
}
```

## State and static data (verbatim first lines)

```js
static P = {
static ATT = {
v = { text: '', mode: 'direct', deep: false, atts: [], menu: null, idx: 0, dismissed: false, focused: false, talking: false, talkT: 0, editing: false, toast: null };
```

## Methods

`up` · `taRef` · `componentDidMount` · `componentWillUnmount` · `componentDidUpdate` · `grow` · `st` · `busy` · `focusEnd` · `flash` · `startTalk` · `words` · `endTalk` · `micDown` · `micUp` · `winDown` · `winUp` · `menuState` · `addAtt` · `actions` · `commands` · `items` · `pick` · `send` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`brain` · `bolt` · `list` · `book` · `mic` · `plus` · `x` · `check` · `arrowUp` · `stop` · `chevDown` · `folder` · `file` · `finder` · `screen` · `clipboard` · `repeat` · `terminal` · `note` · `pencil` · `paperclip` · `hand`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    bolt: [['path', { d: 'M13 2 3 14h9l-1 8 10-12h-9l1-8z' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11' }], ['circle', { cx: 4.5, cy: 6, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 12, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 18, r: 1, fill: 'currentColor' }]],
    book: [['path', { d: 'M4 19.5A2.5 2.5 0 0 1 6.5 17H20V3H6.5A2.5 2.5 0 0 0 4 5.5z' }], ['path', { d: 'M4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5' }]],
    mic: [['rect', { x: 9, y: 2, width: 6, height: 12, rx: 3 }], ['path', { d: 'M19 10v1a7 7 0 0 1-14 0v-1M12 18v4' }]],
    plus: [['path', { d: 'M5 12h14M12 5v14' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    arrowUp: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }]],
    file: [['path', { d: 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z' }], ['path', { d: 'M14 2v4a2 2 0 0 0 2 2h4' }]],
    finder: [['rect', { x: 3, y: 3, width: 18, height: 18, rx: 4 }], ['path', { d: 'M12 3v8.5c0 1-.6 2-1.5 2.5M8 9v1M16 9v1M8 16c2.4 1.5 5.6 1.5 8 0' }]],
    screen: [['rect', { x: 2, y: 3, width: 20, height: 14, rx: 2 }], ['path', { d: 'M8 21h8M12 17v4' }]],
    clipboard: [['rect', { x: 8, y: 2, width: 8, height: 4, rx: 1 }], ['path', { d: 'M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2' }]],
    repeat: [['path', { d: 'm17 2 4 4-4 4' }], ['path', { d: 'M3 11v-1a4 4 0 0 1 4-4h14M7 22l-4-4 4-4' }], ['path', { d: 'M21 13v1a4 4 0 0 1-4 4H3' }]],
    terminal: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    paperclip: [['path', { d: 'm21 11-9.5 9.5a5 5 0 0 1-7-7L14 4a3.5 3.5 0 0 1 5 5L9.5 18.5a2 2 0 0 1-3-3L15 7' }]],
    hand: [['path', { d: 'M18 11V6a2 2 0 0 0-4 0M14 10V4a2 2 0 0 0-4 0v2M10 10.5V6a2 2 0 0 0-4 0v8' }], ['path', { d: 'M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-5.99-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15' }]],
  };
  static MODES = {
    direct: { label: 'Direct', icon: 'bolt', tone: 'var(--primary-blue)', ph: 'Ask me anything…', key: '⌘1', sub: 'Just do it' },
    plan: { label: 'Plan', icon: 'list', tone: 'var(--status-tool-call)', ph: 'Describe the outcome. You approve a plan first…', key: '⌘2', sub: 'Clarify, propose a plan, then apply' },
    teacher: { label: 'Teacher', icon: 'book', tone: 'var(--status-streaming)', ph: 'Ask, and each step gets explained…', key: '⌘3', sub: 'Explains as it goes' },
  };
  static SPEECH = 'skip the installers and keep anything from this week';
  static FILES = [
    { k: 'folder', t: '~/Downloads', s: 'Folder · 214 items' }, { k: 'folder', t: '~/Documents/School', s: 'Folder · 64 items' },
    { k: 'folder', t: '~/Code/ledger', s: 'Folder · git repo' }, { k: 'file', t: 'Week 6 – Thermodynamics.key', s: 'School/Physics · Oct 15' },
    { k: 'file', t: 'Syllabus-PHYS210.pdf', s: 'School/Physics · Sep 2' }, { k: 'file', t: 'tax-2025-final.pdf', s: 'Documents/Taxes · Apr 9' },
  ];
  static ATT = {
    finder: [{ icon: 'file', label: 'Syllabus-PHYS210.pdf' }, { icon: 'file', label: 'Week 6 slides.key' }, { icon: 'file', label: 'Lab notes.md' }],
    screen: [{ icon: 'screen', label: 'Screen', sub: 'Safari · front window' }],
    clip: [{ icon: 'clipboard', label: 'Clipboard', sub: 'link · developer.apple.com' }],
  };

  v = { text: '', mode: 'direct', deep: false, atts: [], menu: null, idx: 0, dismissed: false, focused: false, talking: false, talkT: 0, editing: false, toast: null };
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  taRef = (el) => { this.ta = el; };
  componentDidMount() { this.hover = false; window.addEventListener('keydown', this.winDown); window.addEventListener('keyup', this.winUp); this.grow(); }
  componentWillUnmount() { window.removeEventListener('keydown', this.winDown); window.removeEventListener('keyup', this.winUp); window.removeEventListener('mouseup', this.micUp); clearInterval(this.ti); clearTimeout(this.tt); }
  componentDidUpdate() { this.grow(); }
  grow() { const el = this.ta; if (!el) return; el.style.height = 'auto'; el.style.height = Math.min(el.scrollHeight, 180) + 'px'; }
  st() { return this.props.agentState || 'idle'; }
  busy() { const s = this.st(); return s === 'running' || s === 'waiting'; }
  focusEnd() { setTimeout(() => { if (this.ta) { this.ta.focus(); this.ta.setSelectionRange(9999, 9999); } }, 15); }
  flash(kind, text) { this.up({ toast: { kind, text } }); clearTimeout(this.tt); this.tt = setTimeout(() => this.up({ toast: null }), 2000); }

  startTalk() {
    if (this.v.talking) return;
    this.t0 = performance.now(); this.up({ talking: true, talkT: 0, menu: null });
    clearInterval(this.ti); this.ti = setInterval(() => this.up({ talkT: (performance.now() - this.t0) / 1000 }), 70);
  }
  words(t) { const w = Component.SPEECH.split(' '); return w.slice(0, Math.max(0, Math.floor((t - 0.4) / 0.28))).join(' '); }
  endTalk(cancel) {
    if (!this.v.talking) return;
    clearInterval(this.ti); window.removeEventListener('mouseup', this.micUp);
    const w = cancel ? '' : this.words(this.v.talkT);
    let text = this.v.text;
    if (w) { const c = w.charAt(0).toUpperCase() + w.slice(1); text = text ? text.replace(/\s*$/, ' ') + c : c; }
    this.up({ talking: false, talkT: 0, text });
    if (cancel) this.flash('muted', 'Voice input cancelled');
    this.focusEnd();
  }
  micDown = (e) => { e.preventDefault(); this.startTalk(); window.addEventListener('mouseup', this.micUp); };
  micUp = () => this.endTalk(false);
  winDown = (e) => { if (!this.hover) return; if (e.key === 'Alt' && !e.repeat) { e.preventDefault(); this.startTalk(); } if (e.key === 'Escape' && this.v.talking) this.endTalk(true); };
  winUp = (e) => { if (e.key === 'Alt' && this.v.talking) this.endTalk(false); };

  menuState() {
    const v = this.v;
    if (v.talking) return null;
    if (v.menu) return { kind: v.menu, q: '' };
    if (v.dismissed) return null;
    const a = /^\/(\S*)$/.exec(v.text); if (a) return { kind: 'slash', q: a[1] };
    const b = /(^|\s)@(\S*)$/.exec(v.text); if (b) return { kind: 'mention', q: b[2] };
    return null;
  }
  addAtt(key) { const add = Component.ATT[key].map((a, k) => ({ ...a, id: key + k + Date.now() })); this.up({ atts: [...this.v.atts.filter(a => !add.some(b => b.label === a.label)), ...add] }); }
  actions() {
    return [
      { icon: 'paperclip', title: 'Add File or Folder…', sub: 'Choose in Finder', kbd: '⌘O', run: () => this.addAtt('finder') },
      { icon: 'finder', title: 'Attach Finder Selection', sub: '3 items selected in Finder', kbd: '⌘⇧F', run: () => this.addAtt('finder') },
      { icon: 'screen', title: 'Read My Screen', sub: 'Safari · front window only', kbd: '⌘⇧S', run: () => this.addAtt('screen') },
      { icon: 'clipboard', title: 'Use Clipboard', sub: 'Link · developer.apple.com/documentation…', kbd: '⌘⇧V', run: () => this.addAtt('clip') },
      { icon: 'repeat', title: 'Repeat Last Task', sub: 'Clean up Downloads · 2 h ago', kbd: '⌘R', run: () => this.up({ text: this.props.lastMsg || '' }) },
      { icon: 'terminal', title: 'Open Terminal Panel', sub: 'Live commands and history', kbd: '⌘J', run: () => this.flash('ok', 'Terminal panel opened') },
      { icon: 'note', title: 'New Note from Reply', sub: 'Saves the last answer to Notes', kbd: '⌘⇧N', run: () => this.flash('ok', 'Saved to Notes · "Downloads cleanup"') },
    ];
  }
  commands() {
    const M = Component.MODES, mode = (m) => () => this.up({ mode: m });
    return [
      { icon: 'bolt', title: '/direct', sub: 'Direct: just do it', kbd: '⌘1', run: mode('direct'), tone: M.direct.tone },
      { icon: 'list', title: '/plan', sub: 'Plan: propose, then apply', kbd: '⌘2', run: mode('plan'), tone: M.plan.tone },
      { icon: 'book', title: '/teach', sub: 'Teacher: explains as it goes', kbd: '⌘3', run: mode('teacher'), tone: M.teacher.tone },
      { icon: 'brain', title: '/deep', sub: this.v.deep ? 'Turn Deep Think off' : 'Deep Think on until you turn it off', kbd: '⌘⇧D', run: () => this.up({ deep: !this.v.deep }), tone: 'var(--info)' },
      { icon: 'screen', title: '/screen', sub: 'Read My Screen', kbd: '⌘⇧S', run: () => this.addAtt('screen') },
      { icon: 'clipboard', title: '/clipboard', sub: 'Use Clipboard', kbd: '⌘⇧V', run: () => this.addAtt('clip') },
      { icon: 'finder', title: '/finder', sub: 'Attach Finder Selection', kbd: '⌘⇧F', run: () => this.addAtt('finder') },
      { icon: 'repeat', title: '/repeat', sub: 'Repeat Last Task', kbd: '⌘R', run: () => this.up({ text: this.props.lastMsg || '' }) },
      { icon: 'terminal', title: '/terminal', sub: 'Open Terminal Panel', kbd: '⌘J', run: () => this.flash('ok', 'Terminal panel opened') },
      { icon: 'note', title: '/note', sub: 'New Note from Reply', kbd: '⌘⇧N', run: () => this.flash('ok', 'Saved to Notes · "Downloads cleanup"') },
    ];
  }
  items(m) {
    if (!m) return [];
    const q = m.q.toLowerCase();
    if (m.kind === 'plus') return this.actions();
    if (m.kind === 'mode') return Object.entries(Component.MODES).map(([k, x]) => ({ icon: x.icon, title: x.label, sub: x.sub + (this.busy() ? ' · from your next message' : ''), kbd: x.key, tone: x.tone, run: () => this.up({ mode: k }) }));
    if (m.kind === 'slash') return this.commands().filter(c => c.title.slice(1).startsWith(q));
    return Component.FILES.filter(f => f.t.toLowerCase().includes(q)).map(f => ({ icon: f.k, title: f.t, sub: f.s, kbd: '', tone: 'var(--primary-blue)', mono: f.k === 'folder', run: () => {
      this.up({ text: this.v.text.replace(/(^|\s)@\S*$/, '$1').replace(/^\s+$/, ''), atts: [...this.v.atts, { id: 'm' + Date.now(), icon: f.k, label: f.t.split('/').pop() }] });
    } }));
  }
  pick(m, it) { if (m.kind === 'slash') this.v.text = ''; Object.assign(this.v, { menu: null, idx: 0, dismissed: false }); it.run(); this.forceUpdate(); this.focusEnd(); }
  send() {
    const v = this.v, t = v.text.trim();
    if (!t && !v.atts.length) return;
    if (this.busy()) {
      this.props.onCorrection && this.props.onCorrection(t || 'See attached');
      this.up({ text: '', atts: [] });
      this.flash('ok', this.st() === 'waiting' ? 'Sent · the agent will revise before asking again' : 'Correction sent · applies from the next step');
      return;
    }
    this.props.onSend && this.props.onSend({ text: t || 'See attached', mode: v.mode, deep: v.deep, atts: v.atts.map(a => ({ label: a.label, icon: a.icon })), edited: v.editing });
    this.up({ text: '', atts: [], editing: false, menu: null, dismissed: false });
  }
  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const h = React.createElement, v = this.v, M = Component.MODES, st = this.st(), busy = this.busy();
    const rm = !!this.props.reduceMotion;
    const mk = (sz, sw) => Object.fromEntries(Object.keys(Component.P).map(k => [k, this.ic(k, sz, sw)]));
    const i = mk(14, 1.8), s = mk(12, 2), xs = mk(10, 2.4);
    const mode = M[v.mode];
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = (c) => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const ghost = this.props.ghostText || '';
    const text = ghost && !v.text ? ghost : v.text;

    const m = this.menuState(), list = this.items(m), idx = Math.min(v.idx, Math.max(0, list.length - 1));
    const menuItems = list.map((it, k) => ({
      iconEl: this.ic(it.icon, 13, 1.9), title: it.title, sub: it.sub, kbd: it.kbd, tFont: it.mono || m.kind === 'slash' ? 'var(--font-mono)' : 'inherit',
      tone: it.tone ? ink(it.tone) : 'var(--fg-2)', iconBg: it.tone ? tint(it.tone, 13) : 'color-mix(in srgb, var(--fg-1) 6%, transparent)',
      bg: k === idx && (m.kind === 'slash' || m.kind === 'mention') ? 'var(--hover-bg)' : (m.kind === 'mode' && it.title === mode.label ? 'color-mix(in srgb, var(--fg-1) 5%, transparent)' : 'transparent'),
      pick: (e) => { e.preventDefault(); this.pick(m, it); }, hover: () => { if (this.v.idx !== k) this.up({ idx: k }); },
    }));

    const onKey = (e) => {
      const d = this.menuState(), L = this.items(d);
      if (e.metaKey && e.key === '.') { e.preventDefault(); if (busy && this.props.onStop) this.props.onStop(); return; }
      if (e.metaKey && ['1', '2', '3'].includes(e.key)) { e.preventDefault(); this.up({ mode: ['direct', 'plan', 'teacher'][+e.key - 1] }); return; }
      if (e.metaKey && e.shiftKey && (e.key === 'd' || e.key === 'D')) { e.preventDefault(); this.up({ deep: !this.v.deep }); return; }
      if (d) {
        const n = Math.max(1, L.length), cur = Math.min(this.v.idx, L.length - 1);
        if (e.key === 'ArrowDown') { e.preventDefault(); this.up({ idx: (cur + 1) % n }); return; }
        if (e.key === 'ArrowUp') { e.preventDefault(); this.up({ idx: (cur - 1 + n) % n }); return; }
        if ((e.key === 'Enter' || e.key === 'Tab') && L.length) { e.preventDefault(); this.pick(d, L[cur]); return; }
        if (e.key === 'Escape') { e.preventDefault(); this.up({ menu: null, dismissed: true }); return; }
      }
      if (e.key === 'Escape' && this.v.editing) { e.preventDefault(); this.up({ editing: false, text: '' }); return; }
      if (e.key === 'ArrowUp' && !this.v.text && !busy && this.props.lastMsg) { e.preventDefault(); this.up({ editing: true, text: this.props.lastMsg }); return; }
      if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); this.send(); }
    };

    const talkText = v.talking ? this.words(v.talkT) : '';
    const bars = Array.from({ length: 10 }, (_, k) => ({ h: (rm ? 4 + (k % 3) * 3 : 3 + Math.round(10 * Math.abs(Math.sin(v.talkT * 7 + k * 0.85)) * (0.45 + 0.55 * Math.abs(Math.sin(v.talkT * 2.1 + k))))) + 'px' }));
    const hasDraft = !!(v.text.trim() || v.atts.length);

    let banner = { show: false };
    if (v.editing) banner = { show: true, icon: this.ic('pencil', 11, 2), text: 'Editing your last message · sends as a new run', kbd: 'Esc', tone: 'var(--fg-2)', bg: 'color-mix(in srgb, var(--fg-1) 5%, transparent)' };
    else if (v.toast) banner = { show: true, icon: this.ic(v.toast.kind === 'muted' ? 'x' : 'check', 11, 2.4), text: v.toast.text, kbd: '', tone: v.toast.kind === 'ok' ? 'var(--success)' : 'var(--fg-2)', bg: 'color-mix(in srgb, var(--fg-1) 5%, transparent)' };

    let field = { stroke: 'var(--glass-stroke)', ring: 'none' };
    if (v.talking) field = { stroke: tint('var(--primary-blue)', 60), ring: '0 0 0 3px ' + tint('var(--primary-blue)', 14) };
    else if (v.focused) field = { stroke: tint('var(--primary-blue)', 52), ring: '0 0 0 1px ' + tint('var(--primary-blue)', 52) };

    let hintL = 'Hold fn to talk · / Commands · @ Files', hintR = '⏎ Send · ⇧⏎ Newline';
    if (st === 'running') { hintL = '⌘. Stop · ⏎ Sends a correction'; hintR = '⇧⏎ Newline'; }
    if (st === 'waiting') { hintL = 'Approve or deny above, or type what to change'; hintR = '⏎ Send'; }
    if (!busy && !v.text && v.focused && this.props.lastMsg) hintL = '↑ Edit last message · / Commands · @ Files';
    if (m && (m.kind === 'slash' || m.kind === 'mention')) { hintL = '↑↓ Choose · ⏎ Insert · Esc Close'; }
    if (v.talking) { hintL = 'Listening · release to stop · Esc cancels'; hintR = ''; }
    if (ghost && !v.text) { hintL = 'Hold fn to talk · / Commands · @ Files'; }

    return {
      i, s, xs, anim: rm ? 'none' : 'cpRise 220ms var(--ease-smooth)',
      menuOpen: !!m, menuItems, menuTitle: m ? { slash: 'Commands', mention: 'Files and Folders', plus: 'Quick Actions', mode: busy ? 'Mode · for your next message' : 'Mode' }[m.kind] : '',
      menuQuery: m && (m.kind === 'slash' || m.kind === 'mention') ? (m.kind === 'slash' ? '/' : '@') + m.q : '', menuEmpty: !!m && !list.length,
      modeUi: { label: mode.label, iconEl: this.ic(mode.icon, 12, 2.1), bg: tint(mode.tone, 12), stroke: tint(mode.tone, 22), fg: ink(mode.tone), tip: `${mode.label} · ${mode.sub} · ⌘1 ⌘2 ⌘3` },
      deepUi: v.deep ? { bg: tint('var(--info)', 12), stroke: tint('var(--info)', 30), fg: ink('var(--info)') } : { bg: 'transparent', stroke: 'var(--glass-stroke)', fg: 'var(--fg-2)' },
      toggleDeep: () => this.up({ deep: !this.v.deep }),
      togglePlus: () => this.up({ menu: this.v.menu === 'plus' ? null : 'plus' }),
      toggleModeMenu: () => this.up({ menu: this.v.menu === 'mode' ? null : 'mode' }),
      plusBg: v.menu === 'plus' ? 'color-mix(in srgb, var(--fg-1) 9%, transparent)' : 'transparent',
      banner, field, hasAtts: v.atts.length > 0,
      atts: v.atts.map(a => ({ iconEl: this.ic(a.icon, 11, 2), label: a.label, sub: a.sub || '', tone: a.icon === 'folder' || a.icon === 'file' ? 'var(--primary-blue)' : 'var(--fg-2)', remove: () => this.up({ atts: this.v.atts.filter(b => b.id !== a.id) }) })),
      text, onText: (e) => this.up({ text: e.target.value, dismissed: false, idx: 0, menu: this.v.menu === 'plus' || this.v.menu === 'mode' ? null : this.v.menu }),
      onKey, onFocus: () => this.up({ focused: true }), onBlur: () => setTimeout(() => this.up({ focused: false, menu: this.v.menu === 'plus' || this.v.menu === 'mode' ? this.v.menu : null }), 120),
      placeholder: st === 'running' ? 'Add a correction…' : st === 'waiting' ? 'Reply, or tell it what to change…' : mode.ph,
      taRef: this.taRef, isTalking: v.talking, notTalking: !v.talking,
      talkText, talkSep: v.text && talkText ? ' ' : '',
      talkCaret: v.talking ? h('span', { style: { display: 'inline-block', width: 2, height: 17, background: 'var(--primary-blue)', verticalAlign: '-3px', marginLeft: 1, borderRadius: 1, animation: rm ? 'none' : 'cpBlink 1s steps(1) infinite' } }) : null,
      talkTimer: `0:${String(Math.floor(v.talkT)).padStart(2, '0')}`, bars, micDown: this.micDown,
      mic: v.talking ? { bg: 'var(--primary-blue)', fg: '#fff', pad: '0 10px 0 8px', hover: 'var(--primary-blue)' } : { bg: 'transparent', fg: 'var(--fg-2)', pad: '0', hover: 'color-mix(in srgb, var(--fg-1) 8%, transparent)' },
      showStop: st === 'running', stop: () => this.props.onStop && this.props.onStop(),
      showSend: st !== 'running' || hasDraft,
      send: () => this.send(), sendTip: busy ? 'Send correction ⏎' : 'Send ⏎',
      sendBg: hasDraft || ghost ? (v.mode === 'direct' ? 'var(--primary-blue)' : ink(mode.tone)) : 'color-mix(in srgb, var(--fg-1) 8%, transparent)', sendFg: hasDraft || ghost ? '#fff' : 'var(--fg-3)',
      hintL, hintR,
      hoverOn: () => { this.hover = true; }, hoverOff: () => { this.hover = false; },
    };
  }
}
```
