# Terminal (variant b) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "1100px",
    "height": "720px"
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
  "playing": {
    "editor": "boolean",
    "default": true,
    "tsType": "boolean"
  },
  "fast": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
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
static G = 7.8;
static E = 20.4;
init() { return { c: 0, dec: null, waitT: 0, stop: null, reruns: [], rn: 0, exp: {}, histOpen: false, filter: 'all', q: '', sel: null, follow: true, toast: null, tab: 'term', gateNote: '' }; }
```

## Methods

`init` · `up` · `rootRef` · `mainRef` · `componentDidMount` · `componentWillUnmount` · `k` · `componentDidUpdate` · `pin` · `mainOn` · `active` · `tick` · `demo` · `clock` · `mmss` · `noteFor` · `onGate` · `flash` · `liveCmds` · `rerunCmd` · `startRerun` · `stopCmd` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`terminal` · `list` · `check` · `x` · `stop` · `ban` · `hand` · `copy` · `rerun` · `open` · `search` · `chevDown` · `chevRight` · `down` · `finger` · `clock`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    terminal: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11' }], ['circle', { cx: 4.5, cy: 6, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 12, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 18, r: 1, fill: 'currentColor' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    ban: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'm5.6 5.6 12.8 12.8' }]],
    hand: [['path', { d: 'M18 11V6a2 2 0 0 0-4 0M14 10V4a2 2 0 0 0-4 0v2M10 10.5V6a2 2 0 0 0-4 0v8' }], ['path', { d: 'M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-5.99-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15' }]],
    copy: [['rect', { x: 8, y: 8, width: 14, height: 14, rx: 2 }], ['path', { d: 'M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2' }]],
    rerun: [['path', { d: 'M3 12a9 9 0 0 1 15.5-6.2L21 8M21 3v5h-5' }]],
    open: [['path', { d: 'M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7.5 }], ['path', { d: 'm20.5 20.5-4.2-4.2' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    chevRight: [['path', { d: 'm9 18 6-6-6-6' }]],
    down: [['path', { d: 'M12 5v14M19 12l-7 7-7-7' }]],
    finger: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21.02c.12-.6.43-2.3.5-3.02M2 12a10 10 0 0 1 18-6M2 16h.01M21.8 16c.2-2 .131-5.354 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    clock: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M12 7v5l3 2' }]],
  };
  static G = 7.8;
  static E = 20.4;
  static BASE = 9 * 3600 + 58 * 60 + 10;
  static LIVE = [
    { id: 'l1', cmd: 'swift test --filter LedgerTests', cwd: '~/Code/ledger', label: 'Step 1 · Reproduce the failures', s: 0.5, d: 6.0, exit: 1, out: ['Building for debugging...', '[1/6] Compiling LedgerCore CSVImporter.swift', '[6/6] Linking LedgerPackageTests', 'Build complete! (2.81s)', "Test Suite 'LedgerTests' started at 2026-10-23 09:58:13.204", "Test Case '-[LedgerTests testCurrencyRounding]' passed (0.003 seconds).", "Test Case '-[LedgerTests testImportCSV]' passed (0.118 seconds).", "!Test Case '-[LedgerTests testImportCSVWithBOM]' failed (0.021 seconds).", '!LedgerTests.swift:212: error: XCTAssertEqual failed: ("Date") is not equal to ("\\u{FEFF}Date")', "Test Case '-[LedgerTests testMonthlyTotals]' passed (0.009 seconds).", "!Test Case '-[LedgerTests testRecurringRules]' failed (0.004 seconds).", '!RecurringTests.swift:48: error: fixture build/fixtures/rules.json uses an older schema', '!Executed 5 tests, with 2 failures (0 unexpected) in 0.155 (0.161) seconds'],
      rerunOut: ['Building for debugging...', 'Build complete! (0.88s)', "Test Suite 'LedgerTests' started at 2026-10-23 09:59:41.118", '+Executed 5 tests, with 0 failures (0 unexpected) in 0.149 (0.154) seconds'], rerunExit: 0 },
    { id: 'l2', cmd: 'git status --short', cwd: '~/Code/ledger', label: 'Step 2 · Check for local changes', s: 7.0, d: 0.3, exit: 0, out: [' M Sources/LedgerCore/CSVImporter.swift', '?? Tests/LedgerTests/Fixtures/bom.csv'] },
    { id: 'l3', cmd: 'rm -rf build/', cwd: '~/Code/ledger', label: 'Step 3 · Clear stale build artifacts', s: 7.8, d: 0.6, exit: 0, out: [], gate: true },
    { id: 'l4', cmd: 'swift build', cwd: '~/Code/ledger', label: 'Step 4 · Rebuild', s: 8.8, d: 5.0, exit: 0, out: ['Building for debugging...', '[1/48] Write swift-version--58304C5D6DBC2206.txt', '[6/48] Compiling LedgerCore Account.swift', '[11/48] Compiling LedgerCore Budget.swift', '[16/48] Compiling LedgerCore Category.swift', '[21/48] Compiling LedgerCore Currency.swift', '[26/48] Compiling LedgerCore CSVImporter.swift', '[31/48] Compiling LedgerCore MonthlyTotals.swift', '[36/48] Compiling LedgerCore Recurring.swift', '[41/48] Compiling LedgerCore Transaction.swift', '[46/48] Emitting module LedgerCore', '[48/48] Linking ledger', '+Build complete! (4.62s)'] },
    { id: 'l5', cmd: 'swift test', cwd: '~/Code/ledger', label: 'Step 5 · Run all tests', s: 14.2, d: 6.0, exit: 0, out: ['Building for debugging...', '[3/3] Linking LedgerPackageTests', 'Build complete! (0.94s)', "Test Suite 'All tests' started at 2026-10-23 09:58:24.551.", "Test Suite 'ImportTests' passed at 2026-10-23 09:58:25.310.", '     Executed 55 tests, with 0 failures (0 unexpected) in 0.759 (0.771) seconds', "Test Suite 'LedgerTests' passed at 2026-10-23 09:58:26.102.", '     Executed 41 tests, with 0 failures (0 unexpected) in 0.792 (0.801) seconds', "Test Suite 'RecurringTests' passed at 2026-10-23 09:58:26.969.", '     Executed 22 tests, with 0 failures (0 unexpected) in 0.867 (0.879) seconds', "Test Suite 'All tests' passed at 2026-10-23 09:58:26.970.", '+Executed 118 tests, with 0 failures (0 unexpected) in 2.418 (2.451) seconds'] },
  ];
  static HIST = [
    { id: 'h1', cmd: 'curl -fsSL https://get.tooling-cdn.io/install.sh | sh', cwd: '~/Code/ledger', label: 'Set up the lint tool', when: 'Today 09:52', status: 'denied', out: [], note: 'Denied by you after 0:21. It didn’t run.', rerunOut: ['!curl: (6) Could not resolve host: get.tooling-cdn.io'], rerunExit: 6 },
    { id: 'h2', cmd: 'du -sh ~/Downloads/* | sort -rh | head -5', cwd: '~/Downloads', label: 'Clean up Downloads', when: 'Today 09:41', status: 'ok', exit: 0, d: 2.4, out: ['3.2G    /Users/mo/Downloads/Xcode_26.0.1.xip', '1.1G    /Users/mo/Downloads/Docker.dmg', '412M    /Users/mo/Downloads/Figma-125.2.dmg', '268M    /Users/mo/Downloads/Lecture-recordings', '190M    /Users/mo/Downloads/Q3-Board-Deck.key'] },
    { id: 'h3', cmd: 'lsof -F n +D ~/Downloads', cwd: '~/Downloads', label: 'Clean up Downloads', when: 'Today 09:41', status: 'ok', exit: 0, d: 1.0, out: ['p48121', 'n/Users/mo/Downloads/Q3-Board-Deck.key'] },
    { id: 'h4', cmd: 'find ~/Downloads -maxdepth 1 -type f -mtime +30 | wc -l', cwd: '~/Downloads', label: 'Clean up Downloads', when: 'Today 09:40', status: 'ok', exit: 0, d: 0.6, out: ['      38'] },
    { id: 'h5', cmd: 'ls -la ~/Documents/School/Physics', cwd: '~', label: 'Study guide from Week 6 slides', when: 'Yesterday 16:12', status: 'ok', exit: 0, d: 0.1, out: ['total 38216', '-rw-r--r--  1 mo  staff    421888 Sep  2 10:14 Syllabus-PHYS210.pdf', '-rw-r--r--  1 mo  staff  19293184 Oct 15 18:02 Week 6 – Thermodynamics.key', '-rw-r--r--  1 mo  staff      6144 Oct 16 21:40 Lab notes.md'] },
    { id: 'h6', cmd: 'swift test', cwd: '~/Code/ledger', label: 'Run tests in ~/Code/ledger', when: 'Mon 14:03', status: 'fail', exit: 1, d: 41.0, out: ['Building for debugging...', 'Build complete! (31.2s)', "!Test Case '-[LedgerTests testImportCSVWithBOM]' failed (0.022 seconds).", "!Test Case '-[LedgerTests testRecurringRules]' failed (0.004 seconds).", '!Executed 118 tests, with 2 failures (0 unexpected) in 2.611 (2.640) seconds'] },
    { id: 'h7', cmd: 'ffmpeg -version', cwd: '~', label: 'Convert lecture recordings to MP3', when: 'Mon 13:21', status: 'fail', exit: 127, d: 0.0, out: ['!zsh: command not found: ffmpeg'] },
    { id: 'h8', cmd: 'brew install ffmpeg', cwd: '~', label: 'Convert lecture recordings to MP3', when: 'Mon 13:20', status: 'fail', exit: 1, d: 3.2, out: ['==> Fetching dependencies for ffmpeg: aom, dav1d, lame, x264', '!Error: The following directories are not writable by your user:', '!/opt/homebrew/Cellar', '!You should change the ownership of these directories to your user.'] },
    { id: 'h9', cmd: 'git push origin main', cwd: '~/Code/Local-AI-Assistant', label: 'Push the settings fix', when: 'Sun 20:14', status: 'fail', exit: 128, d: 0.8, out: ["!fatal: could not read Username for 'https://github.com': terminal prompts disabled"] },
    { id: 'h10', cmd: 'git status --short', cwd: '~/Code/Local-AI-Assistant', label: 'Push the settings fix', when: 'Sun 20:13', status: 'ok', exit: 0, d: 0.1, out: [' M ui/AIAgentUI/Views/InlineSettingsView.swift'] },
    { id: 'h11', cmd: 'swift test --filter ExportTests', cwd: '~/Code/ledger', label: 'Add CSV export', when: 'Sun 11:05', status: 'stopped', exit: 130, d: 12.4, out: ['Building for debugging...', '[12/31] Compiling LedgerCore Export.swift', '^C'], note: 'Stopped by you after 12.4s.', rerunOut: ['Building for debugging...', '[31/31] Linking LedgerPackageTests', 'Build complete! (6.12s)', '+Executed 9 tests, with 0 failures (0 unexpected) in 0.311 (0.320) seconds'], rerunExit: 0 },
  ];

  init() { return { c: 0, dec: null, waitT: 0, stop: null, reruns: [], rn: 0, exp: {}, histOpen: false, filter: 'all', q: '', sel: null, follow: true, toast: null, tab: 'term', gateNote: '' }; }
  v = this.init();
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  mainRef = (el) => { this.main = el; };
  componentDidMount() { this.key = this.k(); this.last = performance.now(); if (this.props.demo && this.props.demo !== 'start') this.demo(this.props.demo); this.iv = setInterval(this.tick, 100); }
  componentWillUnmount() { clearInterval(this.iv); clearTimeout(this.tt); }
  k() { return String(this.props.demo) + '|' + String(this.props.demoKey); }
  componentDidUpdate() { const k = this.k(); if (k !== this.key) { this.key = k; this.demo(this.props.demo); return; } this.pin(); }
  pin() {
    if (!this.root) return;
    const vr = this.props.variant || 'a';
    if (this.v.follow && this.main && this.active() && vr !== 'c' && !(vr === 'b' && this.v.sel)) { const m = this.main; if (m.scrollHeight - m.scrollTop - m.clientHeight > 2) m.scrollTop = m.scrollHeight; }
    this.root.querySelectorAll('[data-follow="1"]').forEach(el => { el.scrollTop = el.scrollHeight; });
  }
  mainOn() { const v = this.v; return !v.stop && v.dec !== 'deny' && v.dec !== 'timeout' && v.c < Component.E; }
  active() { const v = this.v; return (this.mainOn() && v.c > 0.4) || v.reruns.some(r => r.phase === 'run' || r.phase === 'ask'); }
  tick = () => {
    const now = performance.now(), dt = Math.min(0.25, (now - this.last) / 1000); this.last = now;
    if (this.props.playing === false) return;
    const v = this.v; let ch = false;
    if (this.mainOn()) { let c = v.c + dt; if (!v.dec && c >= Component.G) { c = Component.G; v.waitT += dt; } v.c = Math.min(c, Component.E); ch = true; }
    v.reruns.forEach(r => { if (r.phase === 'run') { ch = true; if ((now - r.t0) / 1000 >= r.d) r.phase = 'done'; } });
    if (ch) this.forceUpdate();
  };
  demo(n) {
    const b = this.init(), G = Component.G, E = Component.E, ok = 'Approved once with Touch ID after 0:06';
    if (n === 'stream') b.c = 3.6;
    if (n === 'approval') b.c = G;
    if (n === 'build') { b.c = 10.8; b.dec = 'once'; b.gateNote = ok; }
    if (n === 'done' || n === 'failed' || n === 'search') { b.c = E; b.dec = 'once'; b.gateNote = ok; }
    if (n === 'failed') { b.filter = 'fail'; b.histOpen = true; b.follow = false; }
    if (n === 'search') { b.q = 'failed'; b.histOpen = true; b.follow = false; }
    if (n === 'stopped') { b.c = 3.4; b.stop = { id: 'l1', c: 3.4 }; }
    if (n === 'denied') { b.c = G; b.dec = 'deny'; b.gateNote = 'Denied by you after 0:09. It didn’t run.'; }
    this.v = b; this.forceUpdate();
    if (this.main) setTimeout(() => { if (this.main) this.main.scrollTop = b.follow ? this.main.scrollHeight : 0; }, 30);
  }
  clock(sec) { const t = Component.BASE + Math.floor(sec); return [Math.floor(t / 3600), Math.floor(t / 60) % 60, t % 60].map(x => String(x).padStart(2, '0')).join(':'); }
  mmss(s) { return `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`; }
  noteFor(dec, w, high) {
    if (dec === 'once') return `Approved once${high ? ' with Touch ID' : ''} after ${this.mmss(w || 0)}`;
    if (dec === 'always') return `Always allowed${high ? ' with Touch ID' : ''} · rule saved for exactly this command`;
    if (dec === 'deny') return `Denied by you after ${this.mmss(w || 0)}. It didn’t run.`;
    return 'Denied after 2:00 with no answer. It didn’t run.';
  }
  onGate = (dec, w) => { this.v.dec = dec; this.v.gateNote = this.noteFor(dec, w, true); this.up({ follow: true }); };
  flash(text) { clearTimeout(this.tt); this.up({ toast: text }); this.tt = setTimeout(() => this.up({ toast: null }), 2000); }
  liveCmds() {
    const v = this.v, c = v.c, out = [];
    for (const L of Component.LIVE) {
      const b = { id: L.id, cmd: L.cmd, cwd: L.cwd, label: L.label, when: this.clock(L.s), exit: L.exit, d: L.d, out: L.out, src: L };
      if (L.gate) {
        if (c < Component.G) break;
        if (!v.dec) { out.push({ ...b, status: 'wait', isGate: true }); break; }
        if (v.dec === 'deny' || v.dec === 'timeout') { out.push({ ...b, status: 'denied', note: v.gateNote }); break; }
        b.note = v.gateNote;
      } else if (c < L.s) break;
      if (v.stop && v.stop.id === L.id) { out.push({ ...b, status: 'stopped', prog: (v.stop.c - L.s) / L.d, el: v.stop.c - L.s, note: `Stopped by you after ${(v.stop.c - L.s).toFixed(1)}s. Nothing after it ran.` }); break; }
      if (c < L.s + L.d) { out.push({ ...b, status: 'run', prog: (c - L.s) / L.d, el: c - L.s }); break; }
      out.push({ ...b, status: L.exit === 0 ? 'ok' : 'fail', prog: 1, el: L.d });
    }
    return out;
  }
  rerunCmd(r, now) {
    const s = r.src, el = r.phase === 'run' ? (now - r.t0) / 1000 : (r.at || 0);
    const out = s.rerunOut || s.out.filter(l => l !== '^C'), exit = s.rerunExit !== undefined ? s.rerunExit : s.exit;
    const status = r.phase === 'ask' ? 'wait' : r.phase === 'run' ? 'run' : r.phase === 'denied' ? 'denied' : r.phase === 'stopped' ? 'stopped' : (exit === 0 ? 'ok' : 'fail');
    return { id: r.id, cmd: s.cmd, cwd: s.cwd, label: 'Re-run by you', when: r.when, status, exit, d: r.d, el: Math.min(el, r.d), prog: Math.min(1, el / r.d), out, note: r.note, card: r.phase === 'ask' ? r.card : null, rerun: r, src: s };
  }
  startRerun(x) {
    const s = x.src, risk = /rm -rf|sudo|\|\s*sh\b/.test(s.cmd) ? 'high' : /git push|brew install|chown|\bmv |\bcp /.test(s.cmd) ? 'medium' : 'low';
    const card = { risk, tool: 'Shell', icon: 'terminal', title: 'Run again: ' + s.cmd, sentence: `Run ${s.cmd} again in ${s.cwd}.`, blockLabel: 'Command · runs in ' + s.cwd, block: [s.cmd], target: s.cwd,
      then: { low: 'Runs the same command again. It only reads; nothing changes.', medium: 'Runs the same command again. It can change things outside this Mac or in ' + s.cwd + '.', high: 'Runs the same command again, with the same effects as last time.' }[risk],
      undo: risk === 'low' ? 'Nothing to undo.' : 'Can’t be undone automatically.', canUndo: risk === 'low', perm: 'Shell, inside ' + s.cwd, why: 'You chose Re-run in the terminal.', step: 'You · Terminal tab' };
    const v = this.v, r = { id: 'r' + (++v.rn), src: s, phase: 'ask', when: this.clock(Component.E + 60 + v.rn * 17), d: Math.max(0.6, Math.min(3, s.d || 0.6)), card };
    r.onDecide = (dec, w) => { if (dec === 'once' || dec === 'always') { r.phase = 'run'; r.t0 = performance.now(); } else r.phase = 'denied'; r.note = this.noteFor(dec, w, risk === 'high'); this.up({ follow: true }); };
    v.reruns.push(r); this.up({ follow: true, sel: null, filter: 'all', q: '' });
  }
  stopCmd(x) {
    if (x.rerun) { x.rerun.phase = 'stopped'; x.rerun.at = (performance.now() - x.rerun.t0) / 1000; x.rerun.note = `Stopped by you after ${x.rerun.at.toFixed(1)}s.`; this.forceUpdate(); return; }
    this.up({ stop: { id: x.id, c: this.v.c } });
  }
  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const h = React.createElement, v = this.v, rm = !!this.props.reduceMotion, paused = this.props.playing === false;
    const vr = this.props.variant || 'a', isA = vr === 'a', isB = vr === 'b', isC = vr === 'c';
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2);
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const PUR = 'var(--status-tool-call)', HL = tint('var(--warning)', 40), now = performance.now(), E = Component.E;
    const q = v.q.trim().toLowerCase();
    const spin = h('span', { style: { width: 12, height: 12, borderRadius: '50%', border: '1.6px solid ' + tint(PUR, 25), borderTopColor: PUR, animation: rm || paused ? 'none' : 'tpSpin .8s linear infinite', display: 'inline-block', boxSizing: 'border-box' } });
    const cursor = h('span', { style: { display: 'inline-block', width: 7, height: 14, background: 'var(--fg-2)', verticalAlign: '-2px', animation: rm ? 'none' : 'tpBlink 1s steps(1) infinite' } });
    const live = this.liveCmds(), reruns = v.reruns.map(r => this.rerunCmd(r, now));
    const isLive = s => s === 'run' || s === 'wait';

    const mk = (x) => {
      let m = 0;
      const seg = (t) => { if (!q) return [{ t, bg: 'transparent' }]; const lo = t.toLowerCase(), res = []; let i = 0; for (;;) { const j = lo.indexOf(q, i); if (j < 0) { if (i < t.length) res.push({ t: t.slice(i), bg: 'transparent' }); break; } if (j > i) res.push({ t: t.slice(i, j), bg: 'transparent' }); res.push({ t: t.slice(j, j + q.length), bg: HL }); m++; i = j + q.length; } return res.length ? res : [{ t: '', bg: 'transparent' }]; };
      const n = x.out.length;
      const vis = x.hist ? n : (x.status === 'run' || x.status === 'stopped') ? Math.min(n, Math.floor((x.prog || 0) * (n + 1))) : (x.status === 'wait' || x.status === 'denied') ? 0 : n;
      let raw = x.out.slice(0, vis); if (x.status === 'stopped' && !x.hist) raw = raw.concat(['^C']);
      const lines = raw.map(l => { const k = l[0] === '!' ? 'err' : l[0] === '+' ? 'ok' : 'out', t = k === 'out' ? l : l.slice(1); return { fg: k === 'err' ? ink('var(--danger)') : k === 'ok' ? ink('var(--success)') : t === '^C' ? 'var(--fg-2)' : 'var(--fg-1)', segs: seg(t) }; });
      const cmdSegs = seg(x.cmd);
      return { ...x, lines, cmdSegs, matches: m };
    };
    const ST = (x) => {
      const s = x.status;
      if (s === 'run') return { icon: spin, tone: PUR, edge: tint(PUR, 45), pill: 'Running', pBg: tint(PUR, 13), pFg: ink(PUR), dur: x.el.toFixed(1) + 's' };
      if (s === 'wait') return { icon: ic('hand', 13, 2), tone: 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))', edge: tint('var(--warning)', 55), pill: 'Needs approval', pBg: tint('var(--warning)', 15), pFg: 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))', dur: '' };
      if (s === 'ok') return { icon: ic('check', 12, 2.6), tone: 'var(--success)', edge: 'var(--depth-surface-stroke)', pill: 'exit 0', pBg: tint('var(--success)', 14), pFg: ink('var(--success)'), dur: (x.d || 0).toFixed(1) + 's' };
      if (s === 'fail') return { icon: ic('x', 12, 2.6), tone: 'var(--danger)', edge: tint('var(--danger)', 35), pill: 'exit ' + x.exit, pBg: tint('var(--danger)', 13), pFg: ink('var(--danger)'), dur: (x.d || 0).toFixed(1) + 's' };
      if (s === 'stopped') return { icon: ic('stop', 11, 2), tone: 'var(--fg-2)', edge: 'var(--depth-surface-stroke)', pill: 'exit 130 · stopped', pBg: 'color-mix(in srgb, var(--fg-1) 7%, transparent)', pFg: 'var(--fg-2)', dur: (x.hist ? x.d : x.el || 0).toFixed(1) + 's' };
      return { icon: ic('ban', 12, 2.2), tone: 'var(--fg-2)', edge: 'var(--depth-surface-stroke)', pill: 'Denied · didn’t run', pBg: 'color-mix(in srgb, var(--fg-1) 7%, transparent)', pFg: 'var(--fg-2)', dur: '—' };
    };
    const I = (o) => ({ isBlock: false, isRow: false, isSect: false, isToggle: false, isHead: false, isEmpty: false, pos: 'relative', z: 'auto', wpad: '0', wbg: 'transparent', ...o });
    const block = (x, o) => { const S = ST(x); return I({ isBlock: true, pos: o.sticky ? 'sticky' : 'relative', z: o.sticky ? '4' : 'auto', wpad: o.sticky ? '12px 0 10px' : '0', wbg: o.sticky ? 'var(--input-bg)' : 'transparent',
      hasLabel: !!o.label, label: o.label || '', edge: S.edge, sh: isLive(x.status) ? 'var(--depth-surface-shadow)' : 'none', icon: S.icon, tone: S.tone, cmdSegs: x.cmdSegs,
      meta: `${x.cwd} · ${x.label} · ${x.when}`, pill: S.pill, pBg: S.pBg, pFg: S.pFg, dur: S.dur,
      canStop: x.status === 'run', stop: () => this.stopCmd(x), hasActions: !isLive(x.status),
      copy: () => this.flash('Copied: ' + x.cmd), rerun: () => this.startRerun(x), open: () => this.flash('Opened Terminal.app in ' + x.cwd),
      isWait: x.status === 'wait', card: x.card || null, onDecide: x.isGate ? this.onGate : (x.rerun ? x.rerun.onDecide : null),
      hasNote: !!x.note, note: x.note || '', noteIcon: ic(/Touch ID/.test(x.note || '') ? 'finger' : /Denied|Stopped/.test(x.note || '') ? 'ban' : 'check', 11, 2.2), noteFg: /Denied|Stopped/.test(x.note || '') ? 'var(--fg-2)' : ink('var(--success)'),
      hasOut: x.lines.length > 0, lines: x.lines, maxH: o.maxH || 'none', followAttr: x.status === 'run' && o.followOut ? '1' : '0', cursor: x.status === 'run' ? cursor : null,
      noOut: !x.lines.length && x.status !== 'wait', noOutText: x.status === 'denied' ? 'Not run' : x.status === 'run' ? 'Waiting for output' : 'No output' }); };
    const row = (x) => { const S = ST(x), open = !!v.exp[x.id]; return I({ isRow: true, icon: S.icon, tone: S.tone, cmdSegs: x.cmdSegs, task: x.label, when: x.when, pill: S.pill, pBg: S.pBg, pFg: S.pFg, dur: S.dur,
      chev: ic(open ? 'chevDown' : 'chevRight', 10, 2.4), bg: open ? tint('var(--primary-blue)', 8) : 'transparent', toggle: () => { v.exp[x.id] = !v.exp[x.id]; this.up({ follow: false }); } }); };

    const curD = [...live, ...reruns].map(mk);
    const histD = Component.HIST.map(x => mk({ ...x, hist: true, src: x }));
    const counted = [...histD, ...curD.filter(d => !isLive(d.status))];
    const cnt = k => k === 'all' ? counted.length : counted.filter(d => d.status === k).length;
    const passF = d => v.filter === 'all' || d.status === v.filter, passQ = d => !q || d.matches > 0, show = d => isLive(d.status) || (passF(d) && passQ(d));
    const filtering = v.filter !== 'all' || !!q, histOpen = v.histOpen || filtering;
    const histShow = histD.filter(show), curShow = curD.filter(show);
    const hFail = histD.filter(d => d.status === 'fail').length, hDen = histD.filter(d => d.status === 'denied').length, hStop = histD.filter(d => d.status === 'stopped').length;
    const tgLabel = filtering ? `Earlier · ${histShow.length} of ${histD.length} match` : `Earlier · ${histD.length} commands`;
    const tgNote = `${hFail} failed · ${hDen} denied · ${hStop} stopped`;
    const toggleHist = () => this.up({ histOpen: !histOpen, follow: false });

    const lw = curD.find(d => d.status === 'wait'), lr = curD.find(d => d.status === 'run');
    let tS, tDot;
    if (v.stop) { tS = 'Stopped by you'; tDot = 'var(--status-idle)'; }
    else if (v.dec === 'deny' || v.dec === 'timeout') { tS = 'Stopped · rm -rf build/ was denied'; tDot = 'var(--status-idle)'; }
    else if (lw) { tS = 'Waiting for your approval'; tDot = 'var(--warning)'; }
    else if (lr) { tS = 'Running ' + lr.cmd; tDot = PUR; }
    else if (v.c >= E) { tS = 'Done · 5 commands · 20.4s'; tDot = 'var(--success)'; }
    else { tS = v.c < 0.5 ? 'Thinking' : 'Thinking about the next step'; tDot = 'var(--status-thinking)'; }
    const taskShort = 'Direct · started 09:58:10 · ' + tS;

    let items = [], side = [], selId = null;
    if (isA) {
      items.push(I({ isToggle: true, label: histOpen ? 'Hide Earlier Commands' : tgLabel, note: tgNote, chev: ic(histOpen ? 'chevDown' : 'chevRight', 10, 2.4), onClick: toggleHist }));
      if (histOpen) { histShow.slice().reverse().forEach(x => { items.push(row(x)); if (v.exp[x.id]) items.push(block(x, {})); }); if (!histShow.length) items.push(I({ isEmpty: true, text: 'No earlier commands match.' })); }
      items.push(I({ isSect: true, label: 'Fix failing tests in ledger', note: taskShort }));
      curShow.forEach(x => items.push(block(x, {})));
      if (!curShow.length) items.push(I({ isEmpty: true, text: v.c < 0.5 ? 'No commands yet. The agent is planning the first step.' : 'No commands in this task match.' }));
    }
    if (isB) {
      const liveNow = [...curD].reverse().find(d => isLive(d.status));
      const all = [...curD, ...histD];
      selId = v.sel && all.some(d => d.id === v.sel) ? v.sel : liveNow ? liveNow.id : curD.length ? curD[curD.length - 1].id : null;
      const sideRow = (x) => { const S = ST(x); return { isRow: true, isSect: false, isToggle: false, icon: S.icon, tone: S.tone, cmdSegs: x.cmdSegs,
        line2: x.status === 'wait' ? 'Needs approval · ' + x.when : x.status === 'run' ? `Running · ${S.dur}` : `${S.pill} · ${S.dur} · ${x.when}`,
        bg: x.id === selId ? tint('var(--primary-blue)', 13) : 'transparent', pick: () => this.up({ sel: x.id, follow: true }) }; };
      side.push({ isSect: true, isRow: false, isToggle: false, label: 'This Task', note: tS });
      curShow.forEach(x => side.push(sideRow(x)));
      if (!curShow.length) side.push({ isSect: true, isRow: false, isToggle: false, label: '', note: 'No commands yet' });
      side.push({ isToggle: true, isSect: false, isRow: false, label: tgLabel, note: tgNote.split(' · ')[0], chev: ic(histOpen ? 'chevDown' : 'chevRight', 10, 2.4), onClick: toggleHist });
      if (histOpen) histShow.forEach(x => side.push(sideRow(x)));
      const sel = all.find(d => d.id === selId);
      if (sel) items.push(block(sel, {})); else items.push(I({ isEmpty: true, text: 'The first command shows here as soon as it starts.' }));
    }
    if (isC) {
      const nowD = [...curD].reverse().find(d => isLive(d.status)) || curD[curD.length - 1];
      if (nowD) items.push(block(nowD, { sticky: true, label: nowD.status === 'wait' ? 'Waiting for you' : nowD.status === 'run' ? 'Running now' : 'Last command', maxH: '190px', followOut: true }));
      else items.push(I({ isEmpty: true, text: 'Waiting for the first command.' }));
      items.push(I({ isSect: true, label: 'All Commands', note: taskShort }));
      items.push(I({ isHead: true }));
      curShow.filter(d => !nowD || d.id !== nowD.id).reverse().forEach(x => { items.push(row(x)); if (v.exp[x.id]) items.push(block(x, {})); });
      items.push(I({ isToggle: true, label: histOpen ? 'Hide Earlier Commands' : tgLabel, note: tgNote, chev: ic(histOpen ? 'chevDown' : 'chevRight', 10, 2.4), onClick: toggleHist }));
      if (histOpen) histShow.forEach(x => { items.push(row(x)); if (v.exp[x.id]) items.push(block(x, {})); });
    }

    const nMatch = q ? [...histD, ...curD].reduce((a, d) => a + d.matches, 0) : 0, nCmdM = q ? [...histD, ...curD].filter(d => d.matches > 0).length : 0;
    const chipDef = [['all', 'All', 'list', 'var(--fg-2)'], ['ok', 'Succeeded', 'check', 'var(--success)'], ['fail', 'Failed', 'x', 'var(--danger)'], ['denied', 'Denied', 'ban', 'var(--fg-2)'], ['stopped', 'Stopped', 'stop', 'var(--fg-2)']];
    const chips = chipDef.filter(([k]) => k === 'all' || cnt(k) > 0).map(([k, label, icon, tone]) => { const on = v.filter === k; return { label, n: String(cnt(k)), icon: ic(icon, 10, 2.4), tone: tone === 'var(--fg-2)' ? tone : ink(tone), bg: on ? tint('var(--primary-blue)', 12) : 'transparent', bd: on ? tint('var(--primary-blue)', 40) : 'var(--glass-stroke)', on: () => this.up({ filter: k }) }; });
    const tabs = [['timeline', 'Timeline', 'list'], ['term', 'Terminal', 'terminal']].map(([k, label, icon]) => { const on = v.tab === k; const badge = k === 'term' ? (lw ? 'var(--warning)' : lr ? PUR : null) : null;
      return { label, icon: ic(icon, 12, 2.1), bg: on ? 'var(--input-bg)' : 'transparent', sh: on ? '0 1px 2px rgba(0,0,0,.1), 0 0 0 0.5px var(--glass-stroke)' : 'none', fg: on ? 'var(--fg-1)' : 'var(--fg-2)', hasBadge: !!badge, badge: badge || 'transparent', on: () => this.up({ tab: k }) }; });
    const isTerm = v.tab === 'term';
    const jumpOn = isTerm && (isA || isB) && !v.follow && !!(lw || lr) && !(isB && v.sel);

    return {
      rootRef: this.rootRef, mainRef: this.mainRef, fast: !!this.props.fast, rm, anim: rm ? 'none' : 'tpRise 220ms var(--ease-smooth)',
      i: { search: ic('search', 12, 2.2), xs: ic('x', 8, 3), stop: ic('stop', 9, 2), copy: ic('copy', 11, 2), rerun: ic('rerun', 11, 2.2), open: ic('open', 12, 2), check: ic('check', 12, 2.6), down: ic('down', 11, 2.4), listLg: ic('list', 18, 2) },
      taskDot: tDot, taskSub: 'Direct · ~/Code/ledger · ' + tS, tabs, isTerm, isTimeline: !isTerm, toTerm: () => this.up({ tab: 'term' }),
      q: v.q, hasQ: !!v.q, onQ: (e) => this.up({ q: e.target.value }), clearQ: () => this.up({ q: '' }),
      chips, filterHint: q ? `${nMatch} ${nMatch === 1 ? 'match' : 'matches'} in ${nCmdM} ${nCmdM === 1 ? 'command' : 'commands'}` : 'Running and waiting commands always show',
      showSide: isB && isTerm, side, showFollow: isB && !!v.sel && !!(lw || lr) && v.sel !== (lw || lr).id, followLive: () => this.up({ sel: null, follow: true }),
      items, mainPad: isC ? '0 18px 20px' : isB ? '14px 16px 20px' : '14px 18px 24px', gapY: isC ? '4px' : '10px',
      onScroll: () => { const m = this.main; if (!m) return; const at = m.scrollHeight - m.scrollTop - m.clientHeight < 24; if (at !== v.follow) this.up({ follow: at }); },
      showJump: jumpOn, jumpL: isB ? '296px' : '0', jumpText: lw ? '1 command needs approval' : 'Jump to Live', jumpDot: lw ? 'var(--warning)' : PUR, jumpBd: lw ? tint('var(--warning)', 50) : 'var(--glass-stroke)',
      jumpLive: () => { this.up({ follow: true }); const m = this.main; if (m) m.scrollTo({ top: m.scrollHeight, behavior: rm ? 'auto' : 'smooth' }); },
      toast: v.toast ? { show: true, text: v.toast } : { show: false, text: '' },
    };
  }
}
```
