# Settings (variant a) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "980px",
    "height": "660px"
  },
  "variant": {
    "editor": "enum",
    "options": [
      "a",
      "b",
      "c"
    ],
    "default": "a",
    "tsType": "'a'|'b'|'c'"
  },
  "pane": {
    "editor": "text",
    "default": "",
    "tsType": "string"
  },
  "focusRule": {
    "editor": "text",
    "default": "",
    "tsType": "string"
  },
  "reduceMotion": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
  },
  "demoKey": {
    "editor": null,
    "default": 0,
    "tsType": "number"
  }
}
```

## State and static data (verbatim first lines)

```js
static P = {
static T = [
static R = [
static F = [['~/Downloads', 'rw'], ['~/Documents', 'rw'], ['~/Desktop', 'rw'], ['~/Code', 'rw'], ['~/Pictures', 'r']];
state = (() => {
```

## Methods

`state` · `componentDidUpdate` · `componentWillUnmount` · `ic` · `toast` · `go` · `setVal` · `removeRule` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`folder` · `term` · `pointer` · `note` · `globe` · `key` · `gear` · `cpu` · `eye` · `check` · `list` · `lock` · `fp` · `shield` · `warn` · `trash` · `ok` · `search` · `chevL` · `minus` · `plus` · `x` · `reset` · `sliders`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z' }]],
    term: [['path', { d: 'm4 17 6-6-6-6M12 19h8' }]],
    pointer: [['path', { d: 'M4 4l7 17 2.5-7.5L21 11Z' }]],
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    globe: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18' }]],
    key: [['circle', { cx: 8, cy: 15, r: 4 }], ['path', { d: 'm10.8 12.2 9.2-9.2M17 6l3 3M14 9l2 2' }]],
    gear: [['circle', { cx: 12, cy: 12, r: 3 }], ['path', { d: 'M12 2v3M12 19v3M4.9 4.9 7 7M17 17l2.1 2.1M2 12h3M19 12h3M4.9 19.1 7 17M17 7l2.1-2.1' }]],
    cpu: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2 }], ['path', { d: 'M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4' }]],
    eye: [['path', { d: 'M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z' }], ['circle', { cx: 12, cy: 12, r: 3 }]],
    check: [['path', { d: 'M5 12l5 5L20 7' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11M4 6h.01M4 12h.01M4 18h.01' }]],
    lock: [['rect', { x: 5, y: 11, width: 14, height: 10, rx: 2 }], ['path', { d: 'M8 11V7a4 4 0 0 1 8 0v4' }]],
    fp: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1-.1 2.5-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21c.12-.6.43-2.3.5-3M2 12a10 10 0 0 1 18-6M21.8 16c.2-2 .13-5.35 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    shield: [['path', { d: 'M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.7 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z' }]],
    warn: [['path', { d: 'M10.3 4.2 2.6 18a2 2 0 0 0 1.7 3h15.4a2 2 0 0 0 1.7-3L13.7 4.2a2 2 0 0 0-3.4 0Z' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    trash: [['path', { d: 'M3 6h18M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2' }]],
    ok: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'm8.5 12 2.5 2.5 5-5' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7 }], ['path', { d: 'm20 20-3.5-3.5' }]],
    chevL: [['path', { d: 'm15 18-6-6 6-6' }]], chevR: [['path', { d: 'm9 18 6-6-6-6' }]], chevD: [['path', { d: 'm6 9 6 6 6-6' }]],
    minus: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M8 12h8' }]],
    plus: [['path', { d: 'M12 5v14M5 12h14' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    reset: [['path', { d: 'M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8' }], ['path', { d: 'M3 3v5h5' }]],
    sliders: [['path', { d: 'M4 6h9M17 6h3M4 12h3M11 12h9M4 18h11M19 18h1' }], ['circle', { cx: 15, cy: 6, r: 2 }], ['circle', { cx: 9, cy: 12, r: 2 }], ['circle', { cx: 17, cy: 18, r: 2 }]],
  };
  static T = [
    { id: 'files', name: 'Files', icon: 'folder', tile: '#007AFF', desc: 'Finds, reads, moves, renames and deletes files', acts: [
      ['read', 'Read and search files', 'Only inside your allowed folders', 'allow', 0, 'read and search your files', 'reads or searches your files'],
      ['change', 'Move, rename and copy', 'Every change can be undone from the receipt', 'ask', 0, 'move, rename or copy files', 'moves, renames or copies files'],
      ['trash', 'Move to Trash', 'Put Back from the receipt or the Trash', 'ask', 1, 'move files to the Trash', 'moves files to the Trash'],
      ['perm', 'Delete permanently', 'Skips the Trash and can’t be undone', 'never', 1, 'delete files permanently', 'deletes files permanently']] },
    { id: 'shell', name: 'Shell', icon: 'term', tile: '#48484A', desc: 'Runs terminal commands in zsh', acts: [
      ['in', 'Commands in allowed folders', 'Read-only commands like ls and git status included', 'ask', 0, 'run commands in your allowed folders', 'runs commands in your allowed folders'],
      ['out', 'Commands outside allowed folders', 'Anywhere else on this Mac', 'ask', 1, 'run commands outside your allowed folders', 'runs commands outside your allowed folders'],
      ['net', 'Commands that use the network', 'curl, git push, brew install and similar', 'ask', 0, 'run commands that use the network', 'runs commands that use the network'],
      ['sudo', 'Commands with sudo', 'Runs as administrator', 'ask', 1, 'run commands with sudo', 'runs commands with sudo']] },
    { id: 'computer', name: 'Computer Use', icon: 'pointer', tile: '#AF52DE', desc: 'Operates other apps with its own cursor', acts: [
      ['app', 'Start using an app', 'Asks once per app in each task', 'ask', 0, 'start using an app', 'starts using an app'],
      ['type', 'Click and type in that app', 'Any key or mouse move from you pauses it', 'allow', 0, 'click and type in an app you’ve let it use', 'clicks or types in an app you’ve let it use'],
      ['buy', 'Purchases and payments', 'App Store, Apple Pay and checkout pages', 'ask', 1, 'buy things or make payments', 'buys anything or makes a payment']] },
    { id: 'notes', name: 'Notes', icon: 'note', tile: '#FF9500', desc: 'Summaries, guides, flashcards and tables', acts: [
      ['make', 'Create and edit notes', 'Stored on this Mac', 'allow', 0, 'create and edit notes', 'creates or edits notes'],
      ['del', 'Delete notes', '', 'ask', 0, 'delete notes', 'deletes notes']] },
    { id: 'web', name: 'Web', icon: 'globe', tile: '#5AC8FA', desc: 'Searches and reads web pages', acts: [
      ['search', 'Search the web', '', 'allow', 0, 'search the web', 'searches the web'],
      ['open', 'Open web pages', 'Read only, no forms', 'allow', 0, 'open web pages', 'opens web pages'],
      ['dl', 'Download files', 'Saved to ~/Downloads', 'ask', 0, 'download files', 'downloads files']] },
    { id: 'system', name: 'System and Keychain', icon: 'key', tile: '#8E8E93', desc: 'System Settings and saved passwords', acts: [
      ['set', 'Change System Settings', 'Privacy, network and login items', 'ask', 1, 'change System Settings', 'changes System Settings'],
      ['kc', 'Read passwords and tokens', 'From your login keychain', 'ask', 1, 'read passwords or tokens from your keychain', 'reads passwords or tokens from your keychain']] },
  ].map(t => ({ ...t, acts: t.acts.map(([id, label, sub, def, high, p1, p3]) => ({ id, label, sub, def, high: !!high, p1, p3 })) }));
  static R = [
    { id: 'r1', tool: 'files', verb: 'Move PDFs into', target: '~/Documents/Invoices', where: 'from ~/Downloads only', alt: 'from ~/Downloads and ~/Desktop', from: 'Approved Oct 12 · Tidy Downloads', uses: 31, used: 'Used 31 times · last today 10:41' },
    { id: 'r2', tool: 'shell', verb: 'Run', target: 'git status --short', where: 'in ~/Code/Local-AI-Assistant', alt: 'in any folder under ~/Code', from: 'Approved Oct 19 · Push the settings fix', uses: 14, used: 'Used 14 times · last today 09:02' },
    { id: 'r3', tool: 'shell', verb: 'Run', target: 'swift test', where: 'in ~/Code/ledger', alt: 'in any folder under ~/Code', from: 'Approved Sep 30 · Add CSV export', uses: 22, used: 'Used 22 times · last Sunday' },
    { id: 'r4', tool: 'computer', verb: 'Click and type in', target: 'Safari', where: 'on canvas.ubc.ca only', alt: 'on canvas.ubc.ca and ubc.ca', from: 'Approved Oct 8 · Submit Lab 1', uses: 6, used: 'Used 6 times · last Tuesday' },
    { id: 'r5', tool: 'web', verb: 'Download from', target: 'github.com', where: 'into ~/Downloads', alt: 'into ~/Downloads/GitHub', from: 'Approved Sep 21 · Install SwiftLint', uses: 1, used: 'Not used in 31 days', stale: true },
  ];
  static F = [['~/Downloads', 'rw'], ['~/Documents', 'rw'], ['~/Desktop', 'rw'], ['~/Code', 'rw'], ['~/Pictures', 'r']];
  state = (() => {
    const vals = {}; Component.T.forEach(t => t.acts.forEach(a => { vals[t.id + '.' + a.id] = a.def; }));
    const v = this.props.variant || 'a';
    return { vals, rules: Component.R.map(r => ({ ...r, exp: 'never', alted: false })), folders: Component.F.map(([p, a]) => ({ p, a })), pane: this.props.pane || (v === 'a' ? 'perms' : v === 'b' ? 'tool:shell' : 'can'), edit: null, toast: null, sheet: null, menu: null, q: '', navQ: '', pk: 0, set: { login: true, snap: true, hide8: true, sounds: false, look: 'System', model: 'Gemini 2.5 Pro', think: 'Standard', deep: false, mem: 'This Session', keep: 'Forever' }, flashRule: this.props.focusRule || null };
  })();
  componentDidUpdate(p) {
    if (p.variant !== this.props.variant || p.demoKey !== this.props.demoKey) {
      const v = this.props.variant || 'a';
      this.setState({ pane: this.props.pane || (v === 'a' ? 'perms' : v === 'b' ? 'tool:shell' : 'can'), edit: null, menu: null, sheet: null, flashRule: this.props.focusRule || null });
    }
  }
  componentWillUnmount() { clearTimeout(this.tt); }
  ic(n, sz, sw) { const h = React.createElement; return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] }))); }
  toast(text, undo) { clearTimeout(this.tt); this.setState({ toast: { text, undo } }); this.tt = setTimeout(() => this.setState({ toast: null }), 5000); }
  go(pane) { this.setState(s => ({ pane, edit: null, menu: null, pk: s.pk + 1 })); if (this.sc) this.sc.scrollTop = 0; }
  setVal(t, a, v) {
    const k = t.id + '.' + a.id, cur = this.state.vals[k], rank = { never: 0, ask: 1, allow: 2 };
    if (cur === v) return this.setState({ menu: null });
    if (a.high && v === 'allow') return;
    const apply = () => this.setState(s => ({ vals: { ...s.vals, [k]: v }, sheet: null, menu: null }));
    if (a.high && rank[v] > rank[cur]) {
      this.setState({ menu: null, sheet: { kind: 'touch', title: 'Touch ID Required', body: `Change “${a.label}” in ${t.name} from Never to Ask First. AI Agent will still ask with Touch ID each time.`, ok: apply } });
    } else apply();
  }
  removeRule(r) {
    this.setState(s => ({ rules: s.rules.map(x => x.id === r.id ? { ...x, gone: true } : x), edit: null }));
    this.toast(`Rule removed. ${r.verb} ${r.target} will ask again.`, () => { clearTimeout(this.tt); this.setState(s => ({ rules: s.rules.map(x => x.id === r.id ? { ...x, gone: false } : x), toast: null })); });
  }

  renderVals() {
    const S = this.state, P = this.props, vr = P.variant || 'a', rm = !!P.reduceMotion, T = Component.T;
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2), tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const tool = id => T.find(t => t.id === id);
    const rules = S.rules.filter(r => !r.gone);
    const segOf = (opts, cur, on, dis) => opts.map(([k, label, tip]) => { const sel = cur === k, d = dis && dis(k); return { label, tip: d ? 'High-risk actions always ask with Touch ID' : (tip || ''), icon: null, bg: sel ? 'var(--input-bg)' : 'transparent', sh: sel ? '0 1px 2px rgba(0,0,0,.14)' : 'none', fg: sel ? 'var(--fg-1)' : 'var(--fg-2)', op: d ? 0.35 : 1, cur: d ? 'not-allowed' : 'pointer', on: () => !d && on(k) }; });
    const tog = (k) => { const on = !!S.set[k]; return { bg: on ? 'var(--primary-blue)' : 'color-mix(in srgb, var(--fg-1) 18%, transparent)', x: on ? '15px' : '2px', on: () => this.setState(s => ({ set: { ...s.set, [k]: !on } })) }; };
    const setSeg = (k, opts) => segOf(opts.map(o => [o, o]), S.set[k], v => this.setState(s => ({ set: { ...s.set, [k]: v } })));
    const base = { isForm: true, isSentence: false, isRuleS: false, hasIcon: false, hasMono: false, hasBadge: false, hasSub: false, hasSeg: false, hasTog: false, hasChip: false, btns: [], hasX: false, isEditing: false, anim: 'none', subFg: 'var(--fg-2)' };
    const fin = rows => rows.map((r, k) => ({ ...r, bt: k ? '0.5px solid var(--glass-stroke)' : 'none', rad: k === 0 ? '10px 10px 0 0' : k === rows.length - 1 ? '0 0 10px 10px' : '0' }));
    const highBadge = (a, v) => a.high ? { hasBadge: true, badge: v === 'never' ? 'HIGH RISK' : 'TOUCH ID', badgeIcon: ic(v === 'never' ? 'shield' : 'fp', 10, 2.4), badgeBg: tint('var(--danger)', 13), badgeFg: ink('var(--danger)') } : {};
    const permRow = (t, a) => { const v = S.vals[t.id + '.' + a.id]; return { ...base, label: a.label, hasSub: !!a.sub, sub: a.sub, ...highBadge(a, v), hasSeg: true, seg: segOf([['allow', 'Allow'], ['ask', 'Ask First'], ['never', 'Never']], v, k => this.setVal(t, a, k), k => a.high && k === 'allow') }; };
    const changed = t => t.acts.some(a => S.vals[t.id + '.' + a.id] !== a.def);
    const resetTool = t => ({ label: 'Reset', icon: ic('reset', 11), on: () => { this.setState(s => { const vals = { ...s.vals }; t.acts.forEach(a => { vals[t.id + '.' + a.id] = a.def; }); return { vals }; }); this.toast(`${t.name} reset to defaults.`); } });
    const ruleRow = (r, withTile) => {
      const t = tool(r.tool), ed = S.edit === r.id;
      return { ...base, hasIcon: true, icon: ic(t.icon, 14), iconFg: t.tile, label: r.verb, hasMono: true, mono: r.target, hasSub: true, sub: `${r.alted ? r.alt : r.where} · ${r.used}`, subFg: r.stale ? ink('var(--warning)') : 'var(--fg-2)',
        anim: S.flashRule === r.id && !rm ? 'stFlash 1.4s ease-out 2' : 'none',
        btns: ed ? [] : [{ label: 'Edit', icon: null, on: () => this.setState({ edit: r.id, flashRule: null }) }], isEditing: ed,
        ed: { exact: `${r.verb} ${r.target}`, where: r.alted ? r.alt : r.where, from: r.from, change: () => this.setState(s => ({ rules: s.rules.map(x => x.id === r.id ? { ...x, alted: !x.alted } : x) })),
          exp: segOf([['never', 'Never'], ['30', 'After 30 Days'], ['90', 'After 90 Days']], r.exp, k => this.setState(s => ({ rules: s.rules.map(x => x.id === r.id ? { ...x, exp: k } : x) }))),
          remove: () => this.removeRule(r), done: () => this.setState({ edit: null }) } };
    };
    const folderRows = () => S.folders.map(f => ({ ...base, hasIcon: true, icon: ic('folder', 14), iconFg: 'var(--primary-blue)', label: '', hasMono: true, mono: f.p, hasSeg: true,
      seg: segOf([['r', 'Read Only'], ['rw', 'Read and Change']], f.a, k => this.setState(s => ({ folders: s.folders.map(x => x.p === f.p ? { ...x, a: k } : x) }))),
      hasX: true, x: () => { this.setState(s => ({ folders: s.folders.filter(x => x.p !== f.p) })); this.toast(`${f.p} removed. Tasks there will ask first.`, () => { clearTimeout(this.tt); this.setState(s => ({ folders: [...s.folders, f], toast: null })); }); } }));
    const addFolder = { label: 'Add Folder…', icon: ic('plus', 11, 2.4), on: () => { const next = ['~/Movies', '~/Music', '~/Documents/Archive'].find(p => !S.folders.some(f => f.p === p)); if (next) { this.setState(s => ({ folders: [...s.folders, { p: next, a: 'r' }] })); this.toast(`Added ${next} as Read Only.`); } } };
    const blocked = fin([['~/Library', 'App data and caches'], ['~/.ssh', 'SSH keys'], ['Keychains', 'Only through Read passwords and tokens, with Touch ID']].map(([p, s]) => ({ ...base, hasIcon: true, icon: ic('lock', 14), iconFg: 'var(--fg-2)', label: '', hasMono: true, mono: p, hasSub: true, sub: s, hasChip: false, btns: [] })));

    const general = [
      { id: 'g1', title: 'Panel', rows: fin([
        { ...base, label: 'Open AI Agent', hasSub: true, sub: 'Shows the floating panel from anywhere', hasChip: true, chip: '⌥ Space' },
        { ...base, label: 'Snap to screen edges', hasTog: true, tog: tog('snap') },
        { ...base, label: 'Appearance', hasSeg: true, seg: setSeg('look', ['System', 'Light', 'Dark']) },
        { ...base, label: 'Open at login', hasTog: true, tog: tog('login') }]) },
      { id: 'g2', title: 'Notifications', rows: fin([
        { ...base, label: 'Hide task receipts after 8 seconds', hasSub: true, sub: 'Only when everything succeeded. Receipts with problems stay until you dismiss them.', hasTog: true, tog: tog('hide8') },
        { ...base, label: 'Play a sound when a task needs you', hasTog: true, tog: tog('sounds') }]) },
    ];
    const model = [
      { id: 'm1', title: 'Model', rows: fin([
        { ...base, label: 'Model', hasSeg: true, seg: setSeg('model', ['Gemini 2.5 Pro', 'Gemini 2.5 Flash']) },
        { ...base, label: 'Thinking level', hasSub: true, sub: 'Higher is slower and uses more tokens', hasSeg: true, seg: setSeg('think', ['Low', 'Standard', 'High']) },
        { ...base, label: 'Turn on Deep Think for new tasks', hasTog: true, tog: tog('deep') },
        { ...base, label: 'API key', hasSub: true, sub: 'Stored in your login keychain', btns: [{ label: 'Replace…', icon: null, on: () => this.toast('Opened Replace API Key.') }] }]) },
    ];
    const privacy = [
      { id: 'p1', title: 'Memory and History', rows: fin([
        { ...base, label: 'Memory', hasSub: true, sub: 'What it remembers between tasks', hasSeg: true, seg: setSeg('mem', ['Off', 'This Session', 'Always']) },
        { ...base, label: 'Keep task receipts', hasSub: true, sub: 'Undo needs the receipt', hasSeg: true, seg: setSeg('keep', ['30 Days', '90 Days', 'Forever']) },
        { ...base, label: 'Audit log', hasSub: true, sub: 'Every tool call, approval, denial and file change, kept on this Mac', btns: [{ label: 'Show Audit Log', icon: null, on: () => this.toast('Opened the audit log.') }] },
        { ...base, label: 'Delete all history', hasSub: true, sub: 'Sessions, receipts and the audit log. Notes are kept.', btns: [{ label: 'Delete…', icon: null, on: () => this.setState({ sheet: { kind: 'del', title: 'Delete All History?', body: 'This removes 214 sessions, their receipts and the audit log from this Mac. Undo stops working for past tasks. Notes are kept.', ok: () => { this.setState({ sheet: null }); this.toast('History deleted. Notes were kept.'); } } }) }] }]) },
      { id: 'p2', title: 'Sent to Gemini', note: 'Only what a task needs. Nothing is sent while AI Agent is idle.', rows: fin([
        { ...base, hasIcon: true, icon: ic('check', 13, 2.4), iconFg: 'var(--success)', label: 'Your messages, and names and contents of files a task reads' },
        { ...base, hasIcon: true, icon: ic('check', 13, 2.4), iconFg: 'var(--success)', label: 'Screenshots of the app it’s operating during Computer Use' },
        { ...base, hasIcon: true, icon: ic('x', 13, 2.4), iconFg: 'var(--danger)', label: 'Never: passwords, keychain items, or files outside the task' }]) },
    ];

    let pane = S.pane, paneTitle = '', intro = '', sections = [], hero = null, isSentences = false, noResults = false;
    const rulesIntro = 'Saved when you choose Always Allow on an approval card. Each rule covers exactly that action in that place. Anything different asks again.';
    if (pane === 'general') { paneTitle = 'General'; sections = general; }
    else if (pane === 'model') { paneTitle = 'Model'; sections = model; }
    else if (pane === 'privacy') { paneTitle = 'Privacy'; sections = privacy; }
    else if (pane === 'perms') {
      paneTitle = 'Tool Permissions'; intro = 'Choose what AI Agent does on its own, what it asks about first, and what it never does. High-risk actions can’t be set to Allow; they ask with Touch ID.';
      sections = T.map(t => ({ id: t.id, title: t.name, note: t.desc, hasTile: true, tile: t.tile, icon: ic(t.icon, 12, 2.2), act: changed(t) ? resetTool(t) : null, rows: fin(t.acts.map(a => permRow(t, a))) }));
    } else if (pane === 'rules') {
      paneTitle = 'Allowed Without Asking'; intro = rulesIntro;
      const stale = rules.filter(r => r.stale), act = rules.filter(r => !r.stale);
      sections = [{ id: 'ra', title: `${act.length} Active`, rows: fin(act.map(r => ruleRow(r))), empty: !act.length, emptyText: 'No rules yet.' }];
      if (stale.length) sections.push({ id: 'rs', title: 'Not Used Recently', note: 'Consider removing rules you no longer need.', rows: fin(stale.map(r => ruleRow(r))) });
    } else if (pane === 'folders') {
      paneTitle = 'Folders'; intro = 'AI Agent reads and changes files only inside these folders. Anything outside asks first.';
      sections = [{ id: 'fa', title: 'Allowed Folders', act: addFolder, rows: fin(folderRows()) }, { id: 'fb', title: 'Always Blocked', note: 'Can’t be added, even with approval.', rows: blocked }];
    } else if (pane.startsWith('tool:')) {
      const t = tool(pane.slice(5)), tr = rules.filter(r => r.tool === t.id);
      paneTitle = t.name;
      const na = t.acts.map(a => S.vals[t.id + '.' + a.id]);
      hero = { tile: t.tile, icon: ic(t.icon, 22, 2), name: t.name, desc: t.desc, summary: `${na.filter(v => v === 'allow').length} allowed · ${na.filter(v => v === 'ask').length} ask first · ${na.filter(v => v === 'never').length} never` };
      sections = [{ id: 'tp', title: 'Permissions', act: changed(t) ? resetTool(t) : null, rows: fin(t.acts.map(a => permRow(t, a))) },
        { id: 'tr', title: 'Allowed Without Asking', note: rulesIntro, rows: fin(tr.map(r => ruleRow(r))), empty: !tr.length, emptyText: `No rules for ${t.name}. Choosing Always Allow on an approval card adds one here.` }];
      if (t.id === 'files' || t.id === 'shell') sections.push({ id: 'tf', title: 'Folders', note: t.id === 'files' ? 'Files can only be read and changed inside these.' : 'Shared with Files. Commands outside them ask first.', act: addFolder, rows: fin(folderRows()) });
      if (t.id === 'files') sections.push({ id: 'tb', title: 'Always Blocked', rows: blocked });
    } else if (pane === 'can') {
      paneTitle = 'What It Can Do'; isSentences = true;
      const q = S.q.trim().toLowerCase(), hit = s => !q || s.toLowerCase().includes(q);
      const PH = { allow: 'can', ask: 'asks before it', never: 'can’t' };
      const pill = (k, v) => ({ allow: { label: 'can', fg: ink('var(--success)'), bg: tint('var(--success)', 12), bd: tint('var(--success)', 35) }, ask: { label: 'asks before it', fg: ink('var(--primary-blue)'), bg: tint('var(--primary-blue)', 10), bd: tint('var(--primary-blue)', 32) }, never: { label: 'can’t', fg: 'var(--fg-1)', bg: tint('var(--fg-1)', 7), bd: 'var(--glass-stroke)' } }[v]);
      sections = T.map(t => {
        const rows = t.acts.map(a => {
          const k = t.id + '.' + a.id, v = S.vals[k], ph = v === 'ask' ? a.p3 : a.p1;
          const text = `${t.name} AI Agent ${PH[v]} ${ph} ${a.label}`;
          if (!hit(text)) return null;
          return { ...base, isForm: false, isSentence: true, pre: 'AI Agent', post: ph + '.', tail: '', hasMono: false, ...highBadge(a, v),
            pill: { ...pill(k, v), on: () => this.setState(s => ({ menu: s.menu === k ? null : k })) }, menuOpen: S.menu === k,
            menu: [['allow', 'Allow', `AI Agent can ${a.p1}.`], ['ask', 'Ask First', `AI Agent asks before it ${a.p3}.`], ['never', 'Never', `AI Agent can’t ${a.p1}.`]].map(([o, label, sentence]) => { const d = a.high && o === 'allow'; return { label, sentence: d ? 'High-risk actions always ask with Touch ID.' : sentence, check: o === v ? ic('check', 12, 2.6) : null, op: d ? 0.4 : 1, cur: d ? 'not-allowed' : 'pointer', tip: '', on: () => this.setVal(t, a, o) }; }) };
        }).filter(Boolean);
        return rows.length ? { id: t.id, title: t.name, note: t.desc, hasTile: true, tile: t.tile, icon: ic(t.icon, 12, 2.2), act: changed(t) ? resetTool(t) : null, rows: fin(rows) } : null;
      }).filter(Boolean);
      const max = Math.max(...rules.map(r => r.uses), 1);
      const rr = rules.filter(r => hit(`${r.verb} ${r.target} ${r.alted ? r.alt : r.where} without asking ${tool(r.tool).name}`)).map(r => {
        const t = tool(r.tool);
        return { ...base, isForm: false, isRuleS: true, tile: t.tile, icon: ic(t.icon, 12, 2.2), pre: `It can ${r.verb.toLowerCase()}`, mono: r.target, post: `${r.alted ? r.alt : r.where} without asking.`,
          meter: Math.max(6, Math.round(r.uses / max * 100)) + '%', meterBg: r.stale ? 'var(--warning)' : 'var(--primary-blue)', used: r.used + (r.stale ? '. You may not need this anymore.' : ''), usedFg: r.stale ? ink('var(--warning)') : 'var(--fg-2)', from: r.from,
          anim: S.flashRule === r.id && !rm ? 'stFlash 1.4s ease-out 2' : 'none',
          btns: [{ label: r.stale ? 'Remove' : 'Remove…', on: () => this.removeRule(r) }] };
      });
      if (rr.length || !q) sections.push({ id: 'rules', title: 'Without Asking', note: rulesIntro, rows: fin(rr), empty: !rr.length, emptyText: 'No rules yet.' });
      const fr = S.folders.filter(f => hit(`${f.p} read change files`)).map(f => {
        const k = 'f:' + f.p;
        return { ...base, isForm: false, isSentence: true, pre: 'It can', post: 'files in', hasMono: true, mono: f.p, tail: '.', hasBadge: false,
          pill: { ...(f.a === 'rw' ? { label: 'read and change', fg: ink('var(--success)'), bg: tint('var(--success)', 12), bd: tint('var(--success)', 35) } : { label: 'only read', fg: ink('var(--primary-blue)'), bg: tint('var(--primary-blue)', 10), bd: tint('var(--primary-blue)', 32) }), on: () => this.setState(s => ({ menu: s.menu === k ? null : k })) }, menuOpen: S.menu === k,
          menu: [['r', 'Read Only', `It can only read files in ${f.p}.`], ['rw', 'Read and Change', `It can read and change files in ${f.p}.`]].map(([o, label, sentence]) => ({ label, sentence, check: o === f.a ? ic('check', 12, 2.6) : null, op: 1, cur: 'pointer', tip: '', on: () => this.setState(s => ({ folders: s.folders.map(x => x.p === f.p ? { ...x, a: o } : x), menu: null })) })),
          hasX: true, x: () => { this.setState(s => ({ folders: s.folders.filter(x => x.p !== f.p) })); this.toast(`${f.p} removed. Tasks there will ask first.`, () => { clearTimeout(this.tt); this.setState(s => ({ folders: [...s.folders, f], toast: null })); }); } };
      });
      if (fr.length || !q) sections.push({ id: 'folders', title: 'Folders', note: 'Outside these it asks first. ~/Library, ~/.ssh and keychains are always blocked.', act: addFolder, rows: fin(fr) });
      noResults = !!q && !sections.length;
    }
    sections = sections.map(s => ({ hasTile: false, tile: '', icon: null, hasNote: !!s.note, note: '', hasAct: !!s.act, act: s.act || {}, empty: false, emptyText: '', ...s, hasNote: !!s.note, hasAct: !!s.act, act: s.act || {} }));

    const nq = S.navQ.trim().toLowerCase();
    const item = (pane, label, icon, tile, badge, badgeFg) => ({ label, icon: ic(icon, 12, 2.2), tile, bg: S.pane === pane ? 'var(--hover-bg)' : 'transparent', fg: 'var(--fg-1)', hasBadge: !!badge, badge: badge || '', badgeFg: badgeFg || 'var(--fg-2)', on: () => this.go(pane), _k: label });
    const staleN = rules.filter(r => r.stale).length;
    let nav;
    if (vr === 'a') nav = [{ items: [item('general', 'General', 'gear', '#8E8E93'), item('model', 'Model', 'cpu', '#007AFF')] }, { title: 'Permissions', items: [item('perms', 'Tool Permissions', 'sliders', '#48484A'), item('rules', 'Without Asking', 'check', '#34C759', String(rules.length)), item('folders', 'Folders', 'folder', '#007AFF', String(S.folders.length))] }, { items: [item('privacy', 'Privacy', 'eye', '#5AC8FA')] }];
    else if (vr === 'b') nav = [{ items: [item('general', 'General', 'gear', '#8E8E93'), item('model', 'Model', 'cpu', '#007AFF')] }, { title: 'Tools', items: T.map(t => { const n = rules.filter(r => r.tool === t.id).length; return item('tool:' + t.id, t.name, t.icon, t.tile, n ? `${n} rule${n > 1 ? 's' : ''}` : ''); }) }, { items: [item('privacy', 'Privacy', 'eye', '#5AC8FA')] }];
    else nav = [{ items: [item('general', 'General', 'gear', '#8E8E93'), item('model', 'Model', 'cpu', '#007AFF'), item('can', 'What It Can Do', 'shield', '#34C759', staleN ? String(staleN) : '', ink('var(--warning)')), item('privacy', 'Privacy', 'eye', '#5AC8FA')] }];
    nav = nav.map(g => ({ hasTitle: !!g.title, title: g.title || '', items: g.items.filter(i => !nq || i._k.toLowerCase().includes(nq)) })).filter(g => g.items.length);

    const sh = S.sheet;
    const jump = id => () => { const el = this.sc && this.sc.querySelector(`[data-sec="${id}"]`); if (el) this.sc.scrollTo({ top: el.offsetTop - 70, behavior: rm ? 'auto' : 'smooth' }); };

    return {
      i: { search: ic('search', 13), chevL: ic('chevL', 15), chevR: ic('chevR', 15), chevDS: ic('chevD', 10, 2.6), minus: ic('minus', 15), ok: ic('ok', 14), xS: ic('x', 9, 2.6) },
      scrollRef: el => { this.sc = el; },
      nav, navQ: S.navQ, onNavQ: e => this.setState({ navQ: e.target.value }),
      paneTitle, hasIntro: !!intro, intro, hasHero: !!hero, hero: hero || {}, sections, isSentences, noResults,
      q: S.q, hasQ: !!S.q, onQ: e => this.setState({ q: e.target.value, menu: null }), clearQ: () => this.setState({ q: '' }),
      chips: [...T.map(t => ({ label: t.name, on: jump(t.id) })), { label: 'Without Asking', on: jump('rules') }, { label: 'Folders', on: jump('folders') }],
      hasToast: !!S.toast, toast: S.toast ? { text: S.toast.text, hasUndo: !!S.toast.undo, undo: S.toast.undo } : {},
      hasSheet: !!sh, sheet: sh ? { title: sh.title, body: sh.body, ok: sh.ok, cancel: () => this.setState({ sheet: null }), tone: sh.kind === 'touch' ? 'var(--danger)' : 'var(--warning)', tint: tint(sh.kind === 'touch' ? 'var(--danger)' : 'var(--warning)', 14), icon: ic(sh.kind === 'touch' ? 'fp' : 'trash', 24, 1.8), okIcon: sh.kind === 'touch' ? ic('fp', 13) : null, okLabel: sh.kind === 'touch' ? 'Use Touch ID' : 'Delete History', hasFoot: sh.kind === 'touch', foot: 'Or press Touch ID on your keyboard' } : {},
      inAnim: rm ? 'stFade 150ms ease-out' : 'stIn 200ms cubic-bezier(.2,.8,.2,1)', popAnim: rm ? 'stFade 150ms ease-out' : 'stPop 250ms cubic-bezier(.2,.8,.2,1)', paneAnim: rm ? 'none' : 'stFade 150ms ease-out',
    };
  }
}
```
