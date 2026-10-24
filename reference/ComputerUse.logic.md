# Computer use (variant b) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "1280px",
    "height": "800px"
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
  "dark": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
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
static R = [['Oct 2', 'Whole Foods', 'Groceries', '86.41'], ['Oct 4', 'Shell', 'Transport', '62.10'], ['Oct 9', 'Uniqlo', 'Clothing', '49.90'], ['Oct 13', 'Apple Store', 'Electronics', '129.00'], ['Oct 17', 'Blue Bottle', 'Dining', '18.40'], ['Oct 21', 'Costco', 'Groceries', '66.82']];
static SR = [[0, 1.6], [1.6, 2.4], [2.4, 14.4], [14.4, 15.6], [15.6, 17.4], [17.4, 18.2]];
static G = 16.6;
static E = 18.2;
init() { return { c: 0, dec: null, paused: false, stopped: false, list: true, fixOpen: false, fix: '', notes: {}, toast: null, moveAcc: 0 }; }
```

## Methods

`kfs` · `ts` · `init` · `up` · `rootRef` · `fixRef` · `componentDidMount` · `componentWillUnmount` · `k` · `componentDidUpdate` · `demo` · `running` · `tick` · `takeOver` · `appMove` · `deskDown` · `onKey` · `flash` · `stepAt` · `cursorAt` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`brain` · `check` · `x` · `pause` · `play` · `stop` · `hand` · `pencil` · `send` · `up` · `chevUp` · `chevDown` · `circle` · `dot` · `minus` · `receipt` · `pointer`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    pause: [['rect', { x: 6, y: 5, width: 4, height: 14, rx: 1 }], ['rect', { x: 14, y: 5, width: 4, height: 14, rx: 1 }]],
    play: [['path', { d: 'M7 4v16l13-8z' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    hand: [['path', { d: 'M18 11V6a2 2 0 0 0-4 0M14 10V4a2 2 0 0 0-4 0v2M10 10.5V6a2 2 0 0 0-4 0v8' }], ['path', { d: 'M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-5.99-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15' }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    send: [['path', { d: 'm22 2-7 20-4-9-9-4z' }], ['path', { d: 'M22 2 11 13' }]],
    up: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    chevUp: [['path', { d: 'm18 15-6-6-6 6' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    circle: [['circle', { cx: 12, cy: 12, r: 8 }]],
    dot: [['circle', { cx: 12, cy: 12, r: 4, fill: 'currentColor', stroke: 'none' }]],
    minus: [['path', { d: 'M5 12h14' }]],
    receipt: [['path', { d: 'M4 2v20l2-1 2 1 2-1 2 1 2-1 2 1 2-1 2 1V2l-2 1-2-1-2 1-2-1-2 1-2-1-2 1Z' }], ['path', { d: 'M8 8h8M8 12h8M8 16h5' }]],
    pointer: [['path', { d: 'M4.04 4.65a.5.5 0 0 1 .61-.61l15.5 5.5a.5.5 0 0 1 .06.92l-6.4 2.94a1 1 0 0 0-.48.48l-2.94 6.4a.5.5 0 0 1-.92-.06z' }]],
  };
  static R = [['Oct 2', 'Whole Foods', 'Groceries', '86.41'], ['Oct 4', 'Shell', 'Transport', '62.10'], ['Oct 9', 'Uniqlo', 'Clothing', '49.90'], ['Oct 13', 'Apple Store', 'Electronics', '129.00'], ['Oct 17', 'Blue Bottle', 'Dining', '18.40'], ['Oct 21', 'Costco', 'Groceries', '66.82']];
  static STEPS = ['Read 6 receipts in ~/Documents/Receipts', 'Open the October sheet in Budget 2026', 'Enter the 6 receipts', 'Check the total: $412.63', 'Email the sheet to Sam', 'Write the receipt'];
  static SR = [[0, 1.6], [1.6, 2.4], [2.4, 14.4], [14.4, 15.6], [15.6, 17.4], [17.4, 18.2]];
  static G = 16.6;
  static E = 18.2;
  static COLX = [20, 116, 316, 466];
  static COLW = [96, 200, 150, 120];
  static kfs() {
    const K = [{ t: -1, x: 640, y: 560, d: 0.01, l: 'Starting' }];
    for (let k = 0; k < 6; k++) K.push({ t: k * 0.26, x: 186, y: 134 + 52 * k, d: k ? 0.18 : 0.35, l: 'Reading' });
    K.push({ t: 1.6, x: 360 + 16 + 96 + 48, y: 52 + 36 + 16, d: 0.35, l: 'Clicking' });
    const cx = j => 360 + 20 + Component.COLX[j] + Component.COLW[j] / 2;
    for (let i = 0; i < 6; i++) for (let j = 0; j < 4; j++) K.push({ t: 2.4 + 2 * i + 0.45 * j, x: cx(j), y: 52 + 76 + 28 + 15 + 30 * i, d: j ? 0.2 : 0.3, l: 'Typing' });
    K.push({ t: 14.4, x: cx(3), y: 52 + 76 + 28 + 180 + 16, d: 0.35, l: 'Checking' });
    K.push({ t: 15.6, x: 470, y: 150 + 36 + 15, d: 0.35, l: 'Typing' });
    K.push({ t: 16.1, x: 806, y: 169, d: 0.35, l: 'Waiting for you' });
    K.push({ t: 16.6, x: 806, y: 169, d: 0.01, l: 'Clicking' });
    K.push({ t: 17.4, x: 1160, y: 230, d: 0.45, l: 'Writing' });
    return K;
  }
  static ts(i, j) { return 2.4 + 2 * i + 0.45 * j + (j ? 0.2 : 0.3); }

  init() { return { c: 0, dec: null, paused: false, stopped: false, list: true, fixOpen: false, fix: '', notes: {}, toast: null, moveAcc: 0 }; }
  v = this.init();
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  fixRef = (el) => { if (el && el !== this._fx) { this._fx = el; setTimeout(() => el.focus(), 0); } };
  componentDidMount() { this.K = Component.kfs(); this.key = this.k(); this.last = performance.now(); if (this.props.demo && this.props.demo !== 'start') this.demo(this.props.demo); this.iv = setInterval(this.tick, 50); window.addEventListener('keydown', this.onKey); }
  componentWillUnmount() { clearInterval(this.iv); clearTimeout(this.tt); window.removeEventListener('keydown', this.onKey); }
  k() { return String(this.props.demo) + '|' + String(this.props.demoKey); }
  componentDidUpdate() { const k = this.k(); if (k !== this.key) { this.key = k; this.demo(this.props.demo); } }
  demo(n) {
    const b = this.init(), G = Component.G, E = Component.E;
    if (n === 'typing') b.c = 7.35;
    if (n === 'approval') b.c = G;
    if (n === 'takeover') { b.c = 7.35; b.paused = true; }
    if (n === 'done') { b.c = E; b.dec = 'once'; }
    if (n === 'stopped') { b.c = 9.1; b.stopped = true; }
    if (n === 'denied') { b.c = G; b.dec = 'deny'; }
    if (n === 'fix') { b.c = 7.35; b.fixOpen = true; b.fix = 'Uniqlo is a gift, put it under Gifts'; }
    this.v = b; this.forceUpdate();
  }
  running() { const v = this.v; return !v.paused && !v.stopped && v.dec !== 'deny' && v.dec !== 'timeout' && v.c < Component.E && !(!v.dec && v.c >= Component.G); }
  tick = () => {
    const now = performance.now(), dt = Math.min(0.2, (now - this.last) / 1000); this.last = now;
    if (this.props.playing === false) return;
    const v = this.v; if (!this.running()) { if (!v.dec && v.c >= Component.G && !v.paused) this.forceUpdate(); return; }
    v.c = Math.min(Component.E, v.c + dt); if (!v.dec && v.c > Component.G) v.c = Component.G; this.forceUpdate();
  };
  takeOver() { if (this.running() || (!this.v.dec && this.v.c >= Component.G && !this.v.stopped)) { if (!this.v.paused) this.up({ paused: true, fixOpen: false }); } }
  appMove = (e) => { if (this.v.paused || !this.running()) return; this.v.moveAcc += Math.abs(e.movementX || 0) + Math.abs(e.movementY || 0); if (this.v.moveAcc > 24) { this.v.moveAcc = 0; this.takeOver(); } };
  deskDown = () => { this.takeOver(); };
  onKey = (e) => {
    if (!this.inside) return;
    const tag = (e.target && e.target.tagName) || ''; if (tag === 'INPUT' || tag === 'TEXTAREA' || e.metaKey) return;
    this.takeOver();
  };
  flash(t) { clearTimeout(this.tt); this.up({ toast: t }); this.tt = setTimeout(() => this.up({ toast: null }), 2200); }
  stepAt(c) { const SR = Component.SR; for (let s = 0; s < SR.length; s++) if (c < SR[s][1]) return s; return SR.length; }
  cursorAt(c) {
    const K = this.K || (this.K = Component.kfs()); let k = 0; for (let i = 0; i < K.length; i++) if (K[i].t <= c) k = i;
    const cur = K[k], prev = K[Math.max(0, k - 1)], p = this.props.reduceMotion ? 1 : Math.min(1, Math.max(0, (c - cur.t) / cur.d)), s = p * p * (3 - 2 * p);
    return { x: prev.x + (cur.x - prev.x) * s, y: prev.y + (cur.y - prev.y) * s, l: cur.l };
  }
  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const h = React.createElement, v = this.v, c = v.c, G = Component.G, E = Component.E, R = Component.R, rm = !!this.props.reduceMotion, dark = !!this.props.dark;
    const vr = this.props.variant || 'a', isA = vr === 'a', isB = vr === 'b', isC = vr === 'c';
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2);
    const tint = (col, p) => `color-mix(in srgb, ${col} ${p}%, transparent)`, ink = col => `color-mix(in srgb, ${col} 75%, var(--fg-1))`;
    const BLUE = 'var(--primary-blue)', ORG = 'var(--warning)';
    const waiting = !v.dec && c >= G && !v.stopped, done = v.dec && v.dec !== 'deny' && v.dec !== 'timeout' && c >= E, denied = v.dec === 'deny' || v.dec === 'timeout';
    const ended = done || denied || v.stopped, running = this.running(), paused = v.paused && !ended;
    const step = Math.min(this.stepAt(c), 5);
    const app = dark ? { wall: 'linear-gradient(150deg,#1D2838 0%,#2A2440 55%,#151820 100%)', menu: 'rgba(30,30,34,.55)', menuSolid: '#2A2A2E', menuFg: '#F2F2F4', win: '#1F1F22', bar: '#2A2A2E', line: 'rgba(255,255,255,.1)', paper: 'rgba(255,255,255,.16)', chip: 'rgba(255,255,255,.1)', sel: 'rgba(10,132,255,.22)', tabOn: '#1F1F22' }
      : { wall: 'linear-gradient(150deg,#C9D6E8 0%,#D9D2E6 55%,#E9E2D6 100%)', menu: 'rgba(255,255,255,.55)', menuSolid: '#F2F2F4', menuFg: '#1D1D1F', win: '#FFFFFF', bar: '#F4F4F6', line: 'rgba(0,0,0,.1)', paper: 'rgba(0,0,0,.12)', chip: 'rgba(0,0,0,.06)', sel: 'rgba(0,122,255,.12)', tabOn: '#FFFFFF' };

    const typed = (i, j) => { const t = R[i][j], s = Component.ts(i, j); if (c < s) return ''; return t.slice(0, Math.min(t.length, Math.floor((c - s) / 0.02) + 1)); };
    const caretEl = h('span', { style: { display: 'inline-block', width: 1.5, height: 15, marginLeft: 1, background: BLUE, animation: rm ? 'none' : 'cuBlink 1s steps(1) infinite' } });
    let ai = -1, aj = -1;
    if (step === 2 && !ended) { const tt = c - 2.4; ai = Math.min(5, Math.floor(tt / 2)); aj = Math.min(3, Math.floor((tt - 2 * ai) / 0.45)); }
    const rows = R.map((r, i) => ({ cells: r.map((_, j) => {
      const txt = typed(i, j), on = i === ai && j === aj, full = txt.length === r[j].length;
      const show = j === 3 && txt ? '$' + txt : txt;
      const fixed = j === 2 && i === 2 && v.notes[2] && txt ? 'Gifts' : null;
      return { text: fixed || show, caret: on && !full && running ? caretEl : null, jc: j === 3 ? 'flex-end' : 'flex-start', pr: j === 3 ? '10px' : '0', ring: on ? `inset 0 0 0 2px ${BLUE}` : 'none', bg: on ? app.sel : 'transparent' };
    }) }));
    let sum = 0, nFull = 0; R.forEach((r, i) => { if (typed(i, 3) === r[3]) { sum += parseFloat(r[3]); nFull++; } });
    const chk = step === 3 && !ended, verified = c >= 15.0;
    const total = { text: nFull ? '$' + sum.toFixed(2) : '$0.00', bg: chk && verified ? tint('var(--success)', 14) : 'transparent', ring: chk ? `inset 0 0 0 2px ${verified ? 'var(--success)' : BLUE}` : 'none', fg: verified && nFull === 6 ? ink('var(--success)') : 'var(--fg-1)' };
    const scanK = step === 0 ? Math.min(5, Math.floor(c / 0.26)) : -1;
    const receipts = R.map((r, i) => ({ file: `Receipt-${r[1].replace(/\s+/g, '')}-${r[0].replace(' ', '')}.pdf`.replace('Oct', 'Oct'), meta: `${r[0]} · $${r[3]}`, bg: i === scanK || i === ai ? app.sel : 'transparent' }));
    const sheetTabs = ['September', 'October', 'Summary'].map((t, k) => { const on = k === (c >= 1.9 ? 1 : 0); return { label: t, bg: on ? app.bar : 'transparent', fg: on ? 'var(--fg-1)' : 'var(--fg-2)' }; });
    const toT = 'sam.kim@hey.com', toN = c < 15.7 ? 0 : Math.min(toT.length, Math.floor((c - 15.7) / 0.02));
    const mailShow = c >= 15.6 && !(done || (v.dec && v.dec !== 'deny' && v.dec !== 'timeout' && c >= 17.2));
    const mail = { show: mailShow, to: toT.slice(0, toN), caret: toN < toT.length && running ? caretEl : null, sendRing: waiting ? `0 0 0 2px ${ORG}` : 'none' };

    const cur = this.cursorAt(c), cl = paused ? 'Paused · you’re in control' : waiting ? 'Waiting for you' : cur.l;
    const cCol = paused ? 'var(--status-idle)' : waiting ? ORG : BLUE;
    const cursorEl = ended && done ? null : h('div', { style: { position: 'absolute', left: cur.x - 17, top: cur.y - 17, width: 34, height: 34, zIndex: 5, pointerEvents: 'none', transition: 'opacity 200ms', opacity: v.stopped ? 0.45 : 1 } },
      h('div', { style: { position: 'absolute', inset: 0, borderRadius: '50%', border: `2px solid ${cCol}`, background: tint(cCol, 14), boxShadow: '0 0 0 1.5px rgba(255,255,255,.9), 0 2px 6px rgba(0,0,0,.25)' } }),
      running && !rm ? h('div', { style: { position: 'absolute', inset: -6, borderRadius: '50%', border: `1.5px solid ${cCol}`, animation: 'cuPulse 1.6s ease-in-out infinite' } }) : null,
      h('div', { style: { position: 'absolute', left: 13, top: 13, width: 8, height: 8, borderRadius: '50%', background: cCol, boxShadow: '0 0 0 1.5px #fff' } }),
      h('div', { style: { position: 'absolute', left: 30, top: 30, display: 'inline-flex', alignItems: 'center', gap: 5, height: 20, padding: '0 7px', borderRadius: 6, background: cCol, color: '#fff', font: '600 11px/1 var(--font-system)', whiteSpace: 'nowrap', boxShadow: '0 2px 6px rgba(0,0,0,.2)' } }, this.ic('brain', 11, 2), 'AI Agent · ' + cl));

    const mm = s => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
    const R2 = Component.R;
    let title, sub;
    if (done) { title = 'Done · 6 steps · 18.2s'; sub = 'Sheet filled, total checked, sent to Sam'; }
    else if (denied) { title = 'Stopped · you didn’t allow sending'; sub = 'The email is still a draft in Mail. Nothing was sent.'; }
    else if (v.stopped) { title = `Stopped at step ${step + 1} of 6`; sub = 'Nothing after this point ran. Rows already typed stay in the sheet.'; }
    else if (paused) { title = 'Paused · you’re in control'; sub = `The agent stopped at step ${step + 1} and won’t touch anything until you hand back.`; }
    else if (waiting) { title = 'Waiting for your approval'; sub = 'Step 5 of 6 · Send the October budget to Sam'; }
    else {
      sub = `Step ${step + 1} of 6 · ${Component.STEPS[step]}`;
      title = step === 0 ? `Reading receipt ${scanK + 1} of 6` : step === 1 ? 'Opening the October sheet' : step === 2 ? `Typing ${R2[ai][1]} · $${R2[ai][3]} in row ${ai + 2}` : step === 3 ? (verified ? 'Total matches the receipts: $412.63' : 'Checking the total') : step === 4 ? (c >= G ? 'Sending to Sam' : 'Writing the email to Sam') : 'Writing the receipt';
      if (isC && step === 2) { const ni = aj === 3 ? ai + 1 : ai; title += ni < 6 && ni !== ai ? ` · Next: ${R2[ni][1]}` : ''; }
    }
    const segs = Component.STEPS.map((_, k) => ({ bg: (done || k < step) ? (v.stopped || denied ? 'var(--fg-3)' : 'var(--success)') : k === step && !ended ? (paused ? 'var(--status-idle)' : waiting ? ORG : BLUE) : 'color-mix(in srgb, var(--fg-1) 12%, transparent)' }));
    const ringC = done ? 'var(--success)' : ended ? 'var(--status-idle)' : paused ? 'var(--status-idle)' : waiting ? ORG : BLUE;
    const barRing = h('span', { style: { position: 'relative', width: 30, height: 30, display: 'grid', placeItems: 'center', flex: 'none', color: ringC } },
      h('span', { style: { position: 'absolute', inset: 0, borderRadius: '50%', border: `1.5px solid ${ringC}`, opacity: 0.4, animation: running && !rm ? 'cuPulse 1.6s ease-in-out infinite' : 'none' } }),
      done ? this.ic('check', 14, 2.6) : paused ? this.ic('hand', 14, 2) : ended ? this.ic('stop', 11, 2) : this.ic('brain', 15, 1.7));
    const btn = (label, icon, run, tip) => ({ label, icon: icon ? this.ic(icon, 11, 2.2) : null, run, tip });
    let ctrls;
    if (done) ctrls = [btn('Open Receipt', 'receipt', () => this.flash('Receipt opened in the panel')), btn('Dismiss', null, () => this.flash('Overlay closed'))];
    else if (ended) ctrls = [btn('Open Receipt', 'receipt', () => this.flash('Receipt opened in the panel')), btn('Dismiss', null, () => this.flash('Overlay closed'))];
    else if (paused) ctrls = [btn('Hand Back', 'play', () => this.up({ paused: false }), 'The agent continues from where it stopped'), btn('Stop', 'stop', () => this.up({ stopped: true, paused: false }), 'Stop the task · ⌘⌥Esc')];
    else ctrls = [btn('Pause', 'pause', () => this.up({ paused: true }), 'Pause after this action'), btn('Take Over', 'hand', () => this.up({ paused: true }), 'You drive; the agent watches'), btn('Stop', 'stop', () => this.up({ stopped: true }), 'Stop the task · ⌘⌥Esc')];
    const showFix = !ended && (isB || v.fixOpen);
    const sendFix = () => { const t = v.fix.trim(); if (!t) return; const s = Math.min(step + (step === 2 ? 0 : 1), 5); const notes = { ...v.notes, [s]: [...(v.notes[s] || []), t] }; this.up({ notes, fix: '', fixOpen: isB ? v.fixOpen : false }); this.flash('Correction sent · applies from the next action'); };

    const steps = Component.STEPS.map((t, k) => {
      const isDone = done || k < step, isNow = k === step && !ended, skip = (v.stopped || denied) && k >= step + (denied ? 0 : 1);
      const tone = skip ? 'var(--fg-3)' : isDone ? 'var(--success)' : isNow ? (paused ? 'var(--status-idle)' : waiting ? ORG : BLUE) : 'var(--fg-3)';
      const icon = skip ? ic('minus', 11, 2.4) : isDone ? ic('check', 11, 2.8) : isNow ? (running ? h('span', { style: { width: 10, height: 10, borderRadius: '50%', border: `1.6px solid ${tint(BLUE, 25)}`, borderTopColor: 'var(--primary-blue)', animation: rm ? 'none' : 'cuSpin .8s linear infinite', boxSizing: 'border-box' } }) : ic(paused ? 'hand' : 'dot', 11, 2)) : ic('circle', 11, 2);
      let text = t; if (k === 2 && isNow && ai >= 0) text = `Enter the 6 receipts · ${ai} of 6 done`;
      return { text, icon, tone, fg: skip || (!isDone && !isNow) ? 'var(--fg-2)' : 'var(--fg-1)', w: isNow ? 600 : 400, deco: skip ? 'line-through' : 'none', bg: isNow ? tint(tone, 10) : 'transparent', notes: v.notes[k] || [] };
    });
    const nDone = done ? 6 : Math.min(step, 6);
    const frame = paused ? { c: 'var(--status-idle)', text: 'Paused · you’re in control', icon: this.ic('hand', 11, 2.2) } : waiting ? { c: ORG, text: 'AI Agent is waiting for your approval', icon: this.ic('hand', 11, 2.2) } : ended ? { c: 'transparent', text: '', icon: null } : { c: BLUE, text: 'AI Agent is using Numbers · ⌘⌥Esc stops it', icon: this.ic('brain', 11, 2) };
    const gateCard = { risk: 'medium', tool: 'Computer Use · Mail', icon: 'move', title: 'Send “October budget” to Sam', sentence: 'Click Send in Mail. Sam gets the email with Budget 2026.numbers attached.', blockLabel: 'Exact action', block: ['Mail › New Message › Send', 'To: sam.kim@hey.com · Subject: October budget', 'Attachment: Budget 2026.numbers (284 KB)'], target: 'Mail · sam.kim@hey.com', then: 'The email leaves your Mac and lands in Sam’s inbox.', undo: 'Can’t unsend once it leaves Mail.', canUndo: false, perm: 'Accessibility, to click in Mail', why: 'You asked me to send the finished sheet to Sam.', step: 'Step 5 of 6 · Budget from receipts' };
    const barH = isB ? 92 : showFix ? 92 : 52;

    return {
      rootRef: this.rootRef, fixRef: this.fixRef, isA, isB, isC, rm, fast: !!this.props.fast, app,
      i: { brain: ic('brain', 13, 1.8), check: ic('check', 12, 2.6), hand: ic('hand', 14, 2), pencil: ic('pencil', 12, 2), send: ic('send', 11, 2.2), up: ic('up', 11, 2.6) },
      menuDot: paused ? 'var(--status-idle)' : waiting ? ORG : ended ? (done ? 'var(--success)' : 'var(--status-idle)') : BLUE,
      receipts, sheetTabs, sheetTitle: '', rows, total, mail, cursorEl, frame,
      riseAnim: rm ? 'none' : 'cuRise 260ms var(--ease-smooth)', dropAnim: rm ? 'none' : 'cuDrop 200ms var(--ease-smooth)',
      banner: { show: paused, top: isC ? '62px' : '40px', text: `The agent stopped at step ${step + 1} of 6 and won’t touch anything until you hand back.` },
      resume: () => this.up({ paused: false }), stop: (e) => e.stopPropagation(),
      appMove: this.appMove, deskDown: this.deskDown, enter: () => { this.inside = true; }, leave: () => { this.inside = false; },
      toggleList: () => this.up({ list: !v.list }), listOpen: v.list, listChev: ic(v.list ? 'chevUp' : 'chevDown', 10, 2.4),
      listSub: done ? 'Done · 6 of 6' : ended ? `Stopped · ${nDone} of 6 done` : paused ? `Paused · step ${step + 1} of 6` : waiting ? 'Waiting for you · step 5 of 6' : `Step ${step + 1} of 6 · ${(c).toFixed(1)}s`,
      pct: Math.round((done ? 1 : step / 6 + (step === 2 && ai >= 0 ? ai / 36 : 0)) * 100) + '%', progC: done ? 'var(--success)' : ended ? 'var(--fg-3)' : paused ? 'var(--status-idle)' : waiting ? ORG : BLUE,
      steps,
      gate: { show: waiting && !paused, top: v.list ? '316px' : '96px', lineTop: '169px' }, gateCard,
      onGate: (dec) => { this.up({ dec }); if (dec === 'once' || dec === 'always') this.flash('Sending to Sam'); },
      toast: v.toast ? { show: true, text: v.toast, bottom: (barH + 34) + 'px' } : { show: false, text: '', bottom: '0' },
      bar: { w: isB ? '640px' : isC ? '600px' : '620px', r: '16px', h: '52px', edge: paused ? 'var(--glass-stroke)' : waiting ? tint(ORG, 55) : ended ? 'var(--glass-stroke)' : tint(BLUE, 40) },
      segs, barRing, now: { title, sub }, ctrls,
      showFixBtn: !isB && !ended, toggleFix: () => this.up({ fixOpen: !v.fixOpen }), fixBg: v.fixOpen ? 'color-mix(in srgb, var(--fg-1) 9%, transparent)' : 'transparent',
      showFix, fix: v.fix, onFix: (e) => this.up({ fix: e.target.value }), onFixKey: (e) => { e.stopPropagation(); if (e.key === 'Enter') { e.preventDefault(); sendFix(); } if (e.key === 'Escape') this.up({ fixOpen: false }); },
      fixPh: paused ? 'Tell it what to do differently when you hand back…' : waiting ? 'Tell it what to change before sending…' : 'Tell the agent what to change…',
      sendFix, fixSendBg: v.fix.trim() ? BLUE : 'color-mix(in srgb, var(--fg-1) 8%, transparent)', fixSendFg: v.fix.trim() ? '#fff' : 'var(--fg-3)',
    };
  }
}
```
