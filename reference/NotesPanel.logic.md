# Notes drawer (variant b) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "1080px",
    "height": "700px"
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
v = { notes: [], groups: [], open: true, view: 'list', sel: null, q: '', tag: null, drag: null, over: null, toast: null, fc: { mode: 'flip', i: 0, flip: false, order: null, queue: null, qi: 0, shown: false, right: 0, missed: [], done: false } };
```

## Methods

`up` · `rootRef` · `bodyRef` · `readerRef` · `componentDidMount` · `componentWillUnmount` · `k` · `componentDidUpdate` · `reset` · `resetFc` · `demo` · `onKey` · `cur` · `fcFlip` · `fcStep` · `fcMark` · `flash` · `pick` · `ic` · `preview` · `preview0` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`note` · `search` · `side` · `pin` · `brain` · `folder` · `link` · `chevLeft` · `check` · `x` · `left` · `right` · `shuffle` · `summary` · `points` · `study` · `table` · `timeline` · `formula` · `flash` · `cheat`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7.5 }], ['path', { d: 'm20.5 20.5-4.2-4.2' }]],
    side: [['rect', { x: 3, y: 4, width: 18, height: 16, rx: 2 }], ['path', { d: 'M15 4v16' }]],
    pin: [['path', { d: 'M12 17v5M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z' }]],
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }]],
    link: [['path', { d: 'M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71' }]],
    chevLeft: [['path', { d: 'm15 18-6-6 6-6' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    left: [['path', { d: 'M19 12H5M12 19l-7-7 7-7' }]],
    right: [['path', { d: 'M5 12h14M12 5l7 7-7 7' }]],
    shuffle: [['path', { d: 'M2 18h1.4c1.3 0 2.5-.6 3.3-1.7l6.1-8.6c.7-1.1 2-1.7 3.3-1.7H22M18 2l4 4-4 4M2 6h1.9c1.5 0 2.9.9 3.6 2.2M22 18h-5.9c-1.3 0-2.6-.7-3.3-1.8l-.5-.8M18 14l4 4-4 4' }]],
    summary: [['path', { d: 'M4 6h16M4 10h16M4 14h10M4 18h7' }]],
    points: [['path', { d: 'M10 6h10M10 12h10M10 18h10' }], ['circle', { cx: 5, cy: 6, r: 1.3, fill: 'currentColor' }], ['circle', { cx: 5, cy: 12, r: 1.3, fill: 'currentColor' }], ['circle', { cx: 5, cy: 18, r: 1.3, fill: 'currentColor' }]],
    study: [['path', { d: 'M22 10 12 5 2 10l10 5 10-5z' }], ['path', { d: 'M6 12v5c3 3 9 3 12 0v-5' }]],
    table: [['rect', { x: 3, y: 4, width: 18, height: 16, rx: 2 }], ['path', { d: 'M3 10h18M10 4v16' }]],
    timeline: [['path', { d: 'M12 3v18' }], ['circle', { cx: 12, cy: 7, r: 2 }], ['circle', { cx: 12, cy: 17, r: 2 }], ['path', { d: 'M14 7h6M4 17h6' }]],
    formula: [['path', { d: 'M18 7V4H6l6 8-6 8h12v-3' }]],
    flash: [['rect', { x: 2, y: 6, width: 16, height: 12, rx: 2 }], ['path', { d: 'M6 3h14a2 2 0 0 1 2 2v10' }]],
    cheat: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
  };
  static TYPES = {
    summary: ['Summary', 'var(--primary-blue)'], points: ['Key Points', 'var(--primary-blue)'], study: ['Study Guide', 'var(--status-streaming)'], table: ['Comparison', 'var(--info)'],
    timeline: ['Timeline', 'var(--warning)'], formula: ['Formula Sheet', 'var(--status-tool-call)'], flash: ['Flashcards', 'var(--status-streaming)'], cheat: ['Cheat Sheet', 'var(--fg-2)'],
  };

  v = { notes: [], groups: [], open: true, view: 'list', sel: null, q: '', tag: null, drag: null, over: null, toast: null, fc: { mode: 'flip', i: 0, flip: false, order: null, queue: null, qi: 0, shown: false, right: 0, missed: [], done: false } };
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  bodyRef = (el) => { this.body = el; };
  readerRef = (el) => { this.reader = el; };
  componentDidMount() {
    this.key = this.k(); window.addEventListener('keydown', this.onKey);
    import('./notes-data.js').then(m => { this.D = m; this.reset(); this.demo(this.props.demo); });
  }
  componentWillUnmount() { window.removeEventListener('keydown', this.onKey); clearTimeout(this.tt); }
  k() { return String(this.props.demo) + '|' + String(this.props.demoKey); }
  componentDidUpdate() { const k = this.k(); if (k !== this.key && this.D) { this.key = k; this.reset(); this.demo(this.props.demo); } }
  reset() { const D = this.D; Object.assign(this.v, { notes: D.NOTES.map(n => ({ ...n, tags: [...n.tags] })), groups: [...D.GROUPS], open: true, view: 'list', sel: null, q: '', tag: null, toast: null }); this.resetFc(); }
  resetFc(mode) { this.v.fc = { mode: mode || 'flip', i: 0, flip: false, order: null, queue: null, qi: 0, shown: false, right: 0, missed: [], done: false }; }
  demo(n) {
    const v = this.v, vr = this.props.variant || 'a';
    const openN = (id) => { v.sel = id; v.view = 'note'; };
    if (n === 'closed') v.open = false;
    if (n === 'study') openN('n1');
    if (n === 'flash') openN('n2');
    if (n === 'quiz') { openN('n2'); this.resetFc('quiz'); }
    if (n === 'formula') openN('n4');
    if (n === 'table') openN('n6');
    if (n === 'timeline') openN('n5');
    if (n === 'cheat') openN('n7');
    if (n === 'tag') v.tag = 'midterm';
    if (vr === 'b' && !v.sel) v.sel = 'n1';
    this.forceUpdate();
  }
  onKey = (e) => {
    if (!this.hover) return; const tag = (e.target && e.target.tagName) || ''; if (tag === 'INPUT') return;
    const n = this.cur(); if (!n || n.type !== 'flash') { if (e.key === 'Escape' && this.v.view === 'note' && (this.props.variant || 'a') !== 'b') { e.preventDefault(); this.up({ view: 'list', sel: (this.props.variant === 'c') ? null : this.v.sel }); } return; }
    const fc = this.v.fc;
    if (e.key === ' ') { e.preventDefault(); if (fc.mode === 'flip') this.fcFlip(); else if (!fc.done && !fc.shown) this.up({ fc: { ...fc, shown: true } }); }
    if (fc.mode === 'flip' && e.key === 'ArrowRight') { e.preventDefault(); this.fcStep(1); }
    if (fc.mode === 'flip' && e.key === 'ArrowLeft') { e.preventDefault(); this.fcStep(-1); }
    if (fc.mode === 'quiz' && fc.shown && !fc.done && (e.key === '1' || e.key === '2')) { e.preventDefault(); this.fcMark(e.key === '2'); }
  };
  cur() { return this.v.notes.find(n => n.id === this.v.sel); }
  fcFlip() { const fc = this.v.fc; this.up({ fc: { ...fc, flip: !fc.flip } }); }
  fcStep(d) { const fc = this.v.fc, n = this.cur().cards.length; this.up({ fc: { ...fc, i: (fc.i + d + n) % n, flip: false } }); }
  fcMark(ok) {
    const fc = this.v.fc, q = fc.queue || this.cur().cards.map((_, k) => k), idx = q[fc.qi];
    const nf = { ...fc, queue: q, right: fc.right + (ok ? 1 : 0), missed: ok ? fc.missed : [...fc.missed, idx], qi: fc.qi + 1, shown: false };
    if (nf.qi >= q.length) nf.done = true; this.up({ fc: nf });
  }
  flash(t) { clearTimeout(this.tt); this.up({ toast: t }); this.tt = setTimeout(() => this.up({ toast: null }), 2000); }
  pick(id) {
    const vr = this.props.variant || 'a', v = this.v;
    if (vr === 'c' && v.sel === id) { this.up({ sel: null }); return; }
    if (v.sel !== id) this.resetFc();
    this.up({ sel: id, view: 'note' });
    if (vr === 'c') setTimeout(() => { if (this.reader && this.body) this.body.scrollTop = Math.max(0, this.reader.offsetTop - 64); }, 20);
    if (vr !== 'c' && this.reader) this.reader.scrollTop = 0;
  }
  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }
  preview(n) {
    this.pc = this.pc || {}; if (this.pc[n.id]) return this.pc[n.id];
    return (this.pc[n.id] = this.preview0(n));
  }
  preview0(n) {
    if (n.type === 'flash') return `${n.cards.length} cards. ${n.cards[0][0]}`;
    const out = [];
    n.blocks.forEach(b => { if (b.t === 'p' || b.t === 'q') out.push(b.text); if (b.t === 'ul') out.push(b.items.slice(0, 2).join(' · ')); if (b.t === 'fx') out.push(b.items.slice(0, 3).map(x => x[1]).join('   ')); if (b.t === 'tl') out.push(b.items.filter(x => x[2] !== 'past').slice(0, 2).map(x => x[0] + ' ' + x[1]).join(' · ')); if (b.t === 'table') out.push(b.rows.map(r => r[0]).join(', ')); if (b.t === 'kv') out.push(b.items.slice(0, 3).map(x => x[0]).join('  ')); });
    return out.join(' ').slice(0, 220);
  }

  renderVals() {
    const v = this.v, rm = !!this.props.reduceMotion, vr = this.props.variant || 'a', isA = vr === 'a', isB = vr === 'b', isC = vr === 'c', T = Component.TYPES;
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2);
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const tile = t => { const c = T[t][1]; return c === 'var(--fg-2)' ? { bg: 'color-mix(in srgb, var(--fg-1) 7%, transparent)', fg: 'var(--fg-1)' } : { bg: tint(c, 14), fg: c === 'var(--warning)' ? 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))' : ink(c) }; };
    const q = v.q.trim().toLowerCase();
    const match = n => (!v.tag || n.tags.includes(v.tag)) && (!q || n.title.toLowerCase().includes(q) || n.group.toLowerCase().includes(q) || n.tags.some(t => t.includes(q)) || this.preview(n).toLowerCase().includes(q));
    const shown = v.notes.filter(match);
    const sections = [];
    const pins = shown.filter(n => n.pinned); if (pins.length) sections.push({ label: 'Pinned', icon: ic('pin', 10, 2.2), items: pins });
    v.groups.forEach(g => { const it = shown.filter(n => !n.pinned && n.group === g); if (it.length) sections.push({ label: g, icon: ic('folder', 10, 2.2), items: it }); });
    const vSel = isA ? (v.view === 'note' ? v.sel : null) : v.sel;
    const moveTo = (dragId, target) => {
      const a = v.notes, from = a.findIndex(n => n.id === dragId); if (from < 0 || dragId === target.id) return;
      const [m] = a.splice(from, 1); m.group = target.group; m.pinned = target.pinned; const to = a.findIndex(n => n.id === target.id); a.splice(to, 0, m);
    };
    const rowFor = (n) => {
      const tl = tile(n.type), on = n.id === vSel;
      return { isHead: false, isRow: true, title: n.title, sub: `${T[n.type][0]} · ${n.updated}${isC ? ' · ' + n.tags.join(', ') : ''}`, pinned: n.pinned, icon: ic(n.type, 13, 2), tileBg: tl.bg, tileFg: tl.fg,
        hasPrev: isC, prev: isC ? this.preview(n) : '',
        pad: isC ? '11px 12px' : '7px 8px', rad: isC ? '12px' : '8px', bd: isC ? '0.5px solid var(--depth-surface-stroke)' : '0.5px solid transparent', sh: isC ? 'var(--depth-surface-shadow)' : 'none',
        bg: on && !isC ? tint('var(--primary-blue)', 13) : isC ? 'var(--card-bg)' : 'transparent', hov: on && !isC ? tint('var(--primary-blue)', 13) : isC ? 'var(--input-bg)' : 'var(--hover-bg)',
        dropMark: !!v.drag && v.over === n.id && v.drag !== n.id,
        pick: () => this.pick(n.id),
        dragStart: (e) => { e.dataTransfer.setData('text/plain', n.id); e.dataTransfer.effectAllowed = 'move'; this.v.drag = n.id; },
        dragOver: (e) => { if (!this.v.drag) return; e.preventDefault(); if (this.v.over !== n.id) this.up({ over: n.id }); },
        drop: (e) => { e.preventDefault(); const id = this.v.drag; moveTo(id, n); this.up({ drag: null, over: null }); if (id && id !== n.id) this.flash('Moved to ' + (n.pinned ? 'Pinned' : n.group)); } };
    };
    const all = [];
    sections.forEach((s, si) => { all.push({ isHead: true, isRow: false, label: s.label, icon: s.icon, n: String(s.items.length), hp: si ? '14px 6px 6px' : '6px 6px 6px' }); s.items.forEach(n => all.push({ ...rowFor(n), id: n.id })); });
    let rowsA = all, rowsB = [];
    if (isC && v.sel) { const k = all.findIndex(r => r.id === v.sel); if (k >= 0) { rowsA = all.slice(0, k); rowsB = all.slice(k + 1); } }
    const n = this.cur();
    const hasReader = !!n && (isB || (isA && v.view === 'note') || (isC && rowsA.length !== all.length));
    const showList = isB || isC || v.view === 'list';
    const g = {
      a: { l: '292px', w: '340px', cols: '1fr', rows: '1fr', bodyOv: 'hidden', listOv: 'auto', listDisp: showList ? 'flex' : 'none', listGap: '1px', listPad: '6px 8px 12px', listBd: 'none', rc: '1', rr: '1', readOv: 'auto', readM: '0', readR: '0', readBd: 'none', readBg: 'transparent', readSh: 'none', readPad: '12px 16px 20px', searchW: '150px' },
      b: { l: '32px', w: '600px', cols: '228px minmax(0,1fr)', rows: '1fr', bodyOv: 'hidden', listOv: 'auto', listDisp: 'flex', listGap: '1px', listPad: '6px 8px 12px', listBd: '0.5px solid var(--glass-stroke)', rc: '2', rr: '1', readOv: 'auto', readM: '0', readR: '0', readBd: 'none', readBg: 'transparent', readSh: 'none', readPad: '12px 18px 20px', searchW: '200px' },
      c: { l: '252px', w: '380px', cols: '1fr', rows: 'auto auto auto', bodyOv: 'auto', listOv: 'visible', listDisp: 'flex', listGap: '8px', listPad: '8px 10px 2px', listBd: 'none', rc: '1', rr: '2', readOv: 'visible', readM: '6px 10px 2px', readR: '12px', readBd: '1px solid color-mix(in srgb, var(--primary-blue) 35%, transparent)', readBg: 'var(--input-bg)', readSh: 'var(--depth-floating-shadow)', readPad: '12px 14px 16px', searchW: '150px' },
    }[vr];
    g.disp = isC ? 'block' : 'grid';
    g.tf = v.open ? 'none' : 'translateX(36px) scale(.985)'; g.op = v.open ? 1 : 0; g.pe = v.open ? 'auto' : 'none';
    g.tr = rm ? 'opacity 150ms' : 'transform 300ms cubic-bezier(0.33,1,0.68,1), opacity 200ms ease';

    const tc = {}; v.notes.forEach(x => x.tags.forEach(t => { tc[t] = (tc[t] || 0) + 1; }));
    const tagsAll = Object.keys(tc).sort((a, b) => tc[b] - tc[a]).slice(0, isB ? 9 : 6);
    const tags = [{ label: 'All', k: null }, ...tagsAll.map(t => ({ label: t, k: t }))].map(t => { const on = v.tag === t.k; return { label: t.label, bg: on ? tint('var(--primary-blue)', 13) : 'transparent', bd: on ? tint('var(--primary-blue)', 40) : 'var(--glass-stroke)', fg: on ? ink('var(--primary-blue)') : 'var(--fg-1)', on: () => this.up({ tag: on ? null : t.k }) }; });

    let rd = { title: '', blocks: [], tags: [] }, fc = {};
    if (n) {
      const tl = tile(n.type);
      const blocks = n.blocks.map(b => {
        const o = { isH: b.t === 'h', isP: b.t === 'p', isQ: b.t === 'q', isUl: b.t === 'ul', isTable: b.t === 'table', isTl: b.t === 'tl', isFx: b.t === 'fx', isKv: b.t === 'kv', isCards: b.t === 'cards', text: b.text || '', items: [] };
        if (b.t === 'ul') o.items = b.items;
        if (b.t === 'table') { o.cols = `minmax(0,1.1fr) ${b.head.slice(1).map(() => 'minmax(0,1fr)').join(' ')}`; o.trs = [b.head, ...b.rows].map((r, k) => ({ bt: k ? '0.5px solid var(--glass-stroke)' : 'none', bg: k ? 'transparent' : 'color-mix(in srgb, var(--fg-1) 5%, transparent)', cells: r.map((t, j) => ({ t, f: k === 0 ? '600 11px/1.3 var(--font-system)' : j === 0 ? '600 12px/1.35 var(--font-system)' : '400 12px/1.35 var(--font-system)', fg: k === 0 ? 'var(--fg-2)' : t === 'Built in' ? ink('var(--success)') : 'var(--fg-1)' })) })); }
        if (b.t === 'tl') o.items = b.items.map(([when, what, s]) => ({ when, what, f: s === 'key' ? '600 12.5px/1.35 var(--font-system)' : '400 12.5px/1.35 var(--font-system)', fg: s === 'past' ? 'var(--fg-2)' : 'var(--fg-1)',
          dot: s === 'past' ? 'color-mix(in srgb, var(--fg-1) 25%, transparent)' : s === 'next' ? 'var(--primary-blue)' : s === 'key' ? 'var(--warning)' : 'var(--input-bg)', ring: s === 'past' ? 'transparent' : s === 'next' ? 'var(--primary-blue)' : s === 'key' ? 'var(--warning)' : 'color-mix(in srgb, var(--fg-1) 30%, transparent)',
          hasTag: s === 'next' || when === 'Nov 4', tag: s === 'next' ? 'In 8 days' : 'In 13 days', tagBg: s === 'next' ? tint('var(--primary-blue)', 13) : tint('var(--warning)', 15), tagFg: s === 'next' ? ink('var(--primary-blue)') : 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))' }));
        if (b.t === 'fx') o.items = b.items.map((x, k) => ({ name: x[0], expr: x[1], note: x[2], bt: k ? '0.5px solid var(--glass-stroke)' : 'none' }));
        if (b.t === 'kv') o.items = b.items.map((x, k) => ({ k: x[0], v: x[1], bg: k % 2 ? 'transparent' : 'color-mix(in srgb, var(--fg-1) 4%, transparent)' }));
        return o;
      });
      rd = { title: n.title, group: n.group, updated: 'Updated ' + n.updated, tags: n.tags, from: n.from, typeLabel: T[n.type][0], iconSm: ic(n.type, 11, 2.2), tileBg: tl.bg, tileFg: tl.fg, blocks,
        pinText: isA ? '' : (n.pinned ? 'Pinned' : 'Pin'), askText: isA ? '' : 'Ask', pinTip: n.pinned ? 'Unpin' : 'Pin to top', pinBg: n.pinned ? tint('var(--primary-blue)', 12) : 'color-mix(in srgb, var(--fg-1) 7%, transparent)',
        togglePin: () => { n.pinned = !n.pinned; this.flash(n.pinned ? 'Pinned to the top' : 'Unpinned'); },
        ask: () => this.flash('Ask about “' + n.title + '” in the panel'), openTask: () => this.flash('Opens the receipt for “' + n.from + '”') };
      if (n.type === 'flash') {
        const F = v.fc, C = n.cards, mode = (k, label) => { const on = F.mode === k; return { label, bg: on ? 'var(--input-bg)' : 'transparent', sh: on ? '0 1px 2px rgba(0,0,0,.1), 0 0 0 0.5px var(--glass-stroke)' : 'none', fg: on ? 'var(--fg-1)' : 'var(--fg-2)', on: () => { this.resetFc(k); this.forceUpdate(); } }; };
        const B = (label, icon, run, kbd, op) => ({ label, icon: icon ? ic(icon, 11, 2.4) : null, run, kbd: kbd || '', op: op === undefined ? 1 : op });
        fc = { modes: [mode('flip', 'Flip'), mode('quiz', 'Quiz')] };
        if (F.mode === 'flip') {
          const c = C[F.i];
          Object.assign(fc, { progress: `${F.i + 1} of ${C.length}`, showCard: true, showDone: false, front: !F.flip, back: F.flip, q: c[0], a: c[1], label: F.flip ? 'Answer' : 'Question', labelFg: F.flip ? ink('var(--status-streaming)') : 'var(--fg-2)', edge: F.flip ? tint('var(--status-streaming)', 40) : 'var(--depth-surface-stroke)', hint: 'Click or Space to flip', flip: () => this.fcFlip(),
            btnCols: '1fr 1fr 1fr', btns: [B('Previous', 'left', () => this.fcStep(-1), '←'), B('Shuffle', 'shuffle', () => { const o = C.map((_, k) => k).sort(() => Math.random() - 0.5); n.cards = o.map(k => C[k]); this.up({ fc: { ...F, i: 0, flip: false } }); }), B('Next', 'right', () => this.fcStep(1), '→')] });
        } else {
          const qq = F.queue || C.map((_, k) => k), total = qq.length;
          if (F.done) {
            const miss = F.missed.length;
            Object.assign(fc, { progress: `${F.right} of ${total} right`, showCard: false, showDone: true, score: `${F.right} of ${total}`, scoreNote: miss ? `You missed ${miss}. They’re queued for another pass.` : 'All right. These come back in 3 days for spaced review.',
              btnCols: miss ? '1fr 1fr' : '1fr', btns: miss ? [B('Start Over', null, () => { this.resetFc('quiz'); this.forceUpdate(); }), B(`Review ${miss} Missed`, null, () => this.up({ fc: { ...F, queue: F.missed, missed: [], qi: 0, right: 0, done: false, shown: false } }))] : [B('Start Over', null, () => { this.resetFc('quiz'); this.forceUpdate(); })] });
          } else {
            const c = C[qq[F.qi]];
            Object.assign(fc, { progress: `Card ${F.qi + 1} of ${total} · ${F.right} right`, showCard: true, showDone: false, front: !F.shown, back: F.shown, q: c[0], a: c[1], label: F.shown ? 'Answer' : 'Question', labelFg: F.shown ? ink('var(--status-streaming)') : 'var(--fg-2)', edge: F.shown ? tint('var(--status-streaming)', 40) : 'var(--depth-surface-stroke)', hint: F.shown ? 'Did you get it?' : 'Answer in your head, then reveal', flip: () => { if (!F.shown) this.up({ fc: { ...F, shown: true } }); },
              btnCols: F.shown ? '1fr 1fr' : '1fr', btns: F.shown ? [B('Missed It', 'x', () => this.fcMark(false), '1'), B('Got It', 'check', () => this.fcMark(true), '2')] : [B('Show Answer', null, () => this.up({ fc: { ...F, shown: true } }), 'Space')] });
          }
        }
      }
    }
    return {
      rootRef: this.rootRef, bodyRef: this.bodyRef, readerRef: this.readerRef,
      i: { note: ic('note', 14, 2), search: ic('search', 12, 2.2), side: ic('side', 14, 1.9), check: ic('check', 12, 2.6) },
      xs: { pin: ic('pin', 11, 2), chevLeft: ic('chevLeft', 11, 2.6), brain: ic('brain', 12, 1.9), folder: ic('folder', 11, 2), link: ic('link', 11, 2.2) },
      anim: rm ? 'none' : 'npIn 220ms var(--ease-smooth)', flipAnim: rm ? 'none' : 'npFlip 200ms var(--ease-snappy)',
      g, count: String(v.notes.length), countLabel: shown.length === v.notes.length ? `${v.notes.length}` : `${shown.length} of ${v.notes.length}`,
      showHandle: !v.open, openDrawer: () => this.up({ open: true }), closeDrawer: () => this.up({ open: false }),
      hoverOn: () => { this.hover = true; }, hoverOff: () => { this.hover = false; },
      q: v.q, onQ: (e) => this.up({ q: e.target.value }), tags,
      rowsA, rowsB, hasAfter: isC && rowsB.length > 0, noResults: !shown.length, dragEnd: () => this.up({ drag: null, over: null }),
      hasReader, showBack: isA && v.view === 'note', backLabel: 'All Notes', back: () => this.up({ view: 'list' }),
      rd, fc, toast: v.toast ? { show: true, text: v.toast, l: (parseInt(g.l) + parseInt(g.w) / 2) + 'px' } : { show: false, text: '', l: '0' },
    };
  }
}
```
