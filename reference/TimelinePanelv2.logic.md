# Main panel (live log) + composer host — logic and state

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
      "live",
      "plan"
    ],
    "default": "live",
    "tsType": "string"
  },
  "playing": {
    "editor": "boolean",
    "default": true,
    "tsType": "boolean"
  },
  "speed": {
    "editor": "float",
    "default": 1,
    "min": 0.5,
    "max": 2,
    "step": 0.5,
    "tsType": "number"
  },
  "reduceMotion": {
    "editor": "boolean",
    "default": false,
    "tsType": "boolean"
  },
  "restartKey": {
    "editor": null,
    "tsType": "number"
  },
  "faultKey": {
    "editor": null,
    "tsType": "number"
  },
  "jumpKey": {
    "editor": null,
    "tsType": "number"
  },
  "jumpTo": {
    "editor": null,
    "tsType": "string"
  }
}
```

## State and static data (verbatim first lines)

```js
static P = {
static PH = { think: [1.9, 3.6], s1: [3.6, 5.2], t1: [5.2, 6.6], s2: [6.6, 9.0], t2: [9.0, 11.0], s2b: [11.0, 12.0], s3: [12.0, 14.4], t3: [14.4, 15.6] };
static G = 12.0;
static E = 15.6;
init() { return { mode: 'direct', deep: false, atts: [], edited: false, c: 0, dec: null, err: null, stopped: null, events: [], waitT: 0, exp: {}, follow: true, draft: '', pop: false, prompt: null }; }
state = this.init();
```

## Methods

`init` · `scrollRef` · `cardRef` · `componentDidMount` · `componentWillUnmount` · `k` · `componentDidUpdate` · `tick` · `pin` · `set` · `running` · `fault` · `reconnect` · `jump` · `startRun` · `onScroll` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`brain` · `more` · `folder` · `file` · `bolt` · `search` · `terminal` · `globe` · `check` · `checkCircle` · `x` · `chevDown` · `chevUp` · `chevRight` · `paperclip` · `arrowUp` · `arrowDown` · `stop` · `alert` · `move` · `plus` · `receipt` · `refresh` · `pencil` · `list` · `book` · `lock`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    more: [['circle', { cx: 5, cy: 12, r: 1.4, fill: 'currentColor', stroke: 'none' }], ['circle', { cx: 12, cy: 12, r: 1.4, fill: 'currentColor', stroke: 'none' }], ['circle', { cx: 19, cy: 12, r: 1.4, fill: 'currentColor', stroke: 'none' }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }]],
    file: [['path', { d: 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z' }], ['path', { d: 'M14 2v4a2 2 0 0 0 2 2h4' }]],
    bolt: [['path', { d: 'M13 2 3 14h9l-1 8 10-12h-9l1-8z' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7 }], ['path', { d: 'm20 20-3.5-3.5' }]],
    terminal: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
    globe: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20M2 12h20' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    checkCircle: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'm8.5 12 2.5 2.5 4.5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    chevUp: [['path', { d: 'm18 15-6-6-6 6' }]],
    chevRight: [['path', { d: 'm9 18 6-6-6-6' }]],
    paperclip: [['path', { d: 'm21 11-9.5 9.5a5 5 0 0 1-7-7L14 4a3.5 3.5 0 0 1 5 5L9.5 18.5a2 2 0 0 1-3-3L15 7' }]],
    arrowUp: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    arrowDown: [['path', { d: 'M12 5v14M19 12l-7 7-7-7' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    alert: [['path', { d: 'm21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    move: [['path', { d: 'M2 9V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H20a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-1' }], ['path', { d: 'M2 13h10M9 16l3-3-3-3' }]],
    plus: [['path', { d: 'M5 12h14M12 5v14' }]],
    receipt: [['path', { d: 'M4 2v20l2-1 2 1 2-1 2 1 2-1 2 1 2-1 2 1V2l-2 1-2-1-2 1-2-1-2 1-2-1-2 1Z' }], ['path', { d: 'M8 8h8M8 12h8M8 16h5' }]],
    refresh: [['path', { d: 'M3 12a9 9 0 0 1 15.5-6.2L21 8M21 3v5h-5M21 12a9 9 0 0 1-15.5 6.2L3 16M8 16H3v5' }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11' }], ['circle', { cx: 4.5, cy: 6, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 12, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 18, r: 1, fill: 'currentColor' }]],
    book: [['path', { d: 'M4 19.5A2.5 2.5 0 0 1 6.5 17H20V3H6.5A2.5 2.5 0 0 0 4 5.5z' }], ['path', { d: 'M4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5' }]],
    lock: [['rect', { x: 4, y: 11, width: 16, height: 10, rx: 2 }], ['path', { d: 'M8 11V7a4 4 0 0 1 8 0v4' }]],
  };
  static PH = { think: [1.9, 3.6], s1: [3.6, 5.2], t1: [5.2, 6.6], s2: [6.6, 9.0], t2: [9.0, 11.0], s2b: [11.0, 12.0], s3: [12.0, 14.4], t3: [14.4, 15.6] };
  static G = 12.0;
  static E = 15.6;
  static PROMPT = "Clean up Downloads: archive anything older than 30 days and tell me what's using the most space.";

  init() { return { mode: 'direct', deep: false, atts: [], edited: false, c: 0, dec: null, err: null, stopped: null, events: [], waitT: 0, exp: {}, follow: true, draft: '', pop: false, prompt: null }; }
  state = this.init();
  scrollRef = (el) => {
    if (el === this.sc) return;
    this.sc = el;
    if (this.ro) this.ro.disconnect();
    if (el && window.ResizeObserver) {
      this.ro = new ResizeObserver(() => this.pin());
      this.ro.observe(el);
      if (el.firstElementChild) this.ro.observe(el.firstElementChild);
      this.mo = this.mo || new MutationObserver(() => { if (this.sc && this.sc.firstElementChild && this.ro) this.ro.observe(this.sc.firstElementChild); });
      this.mo.disconnect(); this.mo.observe(el, { childList: true });
    }
  };
  cardRef = (el) => { this.card = el; };

  componentDidMount() {
    this.keys = this.k(); this.last = performance.now();
    this.iv = setInterval(this.tick, 50);
    if (this.props.jumpTo && this.props.jumpTo !== 'start') this.jump(this.props.jumpTo);
  }
  componentWillUnmount() { clearInterval(this.iv); if (this.ro) this.ro.disconnect(); if (this.mo) this.mo.disconnect(); }
  k() { const p = this.props; return { r: p.restartKey, f: p.faultKey, j: p.jumpKey }; }
  componentDidUpdate() {
    const n = this.k(), o = this.keys; this.keys = n;
    if (o && n.r !== o.r) { this.set(this.init()); return; }
    if (o && n.f !== o.f) this.fault();
    if (o && n.j !== o.j) this.jump(this.props.jumpTo);
    const el = this.sc;
    if (this.S.follow && el && el.scrollHeight - el.scrollTop - el.clientHeight > 2) el.scrollTop = el.scrollHeight;
  }

  tick = () => {
    const now = performance.now(), dt = Math.min(0.2, (now - this.last) / 1000); this.last = now;
    if (this.props.playing === false) return;
    const s = this.S, G = Component.G, E = Component.E;
    if (s.err || s.stopped !== null || s.dec === 'deny' || s.c >= E) return;
    let c = s.c + dt * (this.props.speed || 1), waitT = s.waitT;
    if (!s.dec && c >= G) { c = G; waitT += dt; }
    if (c > E) c = E;
    if (c !== s.c || waitT !== s.waitT) { this.m = { c, waitT }; this.forceUpdate(); this.pin(); }
  };
  get S() { return { ...this.state, ...(this.m || {}) }; }
  pin() { requestAnimationFrame(() => { const el = this.sc; if (this.S.follow && el && el.scrollHeight - el.scrollTop - el.clientHeight > 2) el.scrollTop = el.scrollHeight; }); }
  set(o) { if ('c' in o || 'waitT' in o) this.m = { c: 'c' in o ? o.c : this.S.c, waitT: 'waitT' in o ? o.waitT : this.S.waitT }; this.setState(o); this.forceUpdate(); if (o.follow !== false) this.pin(); }
  running() { const s = this.S; return s.c >= 1.8 && !s.err && s.stopped === null && s.dec !== 'deny' && s.c < Component.E && !(!s.dec && s.c >= Component.G); }
  fault() {
    if (!this.running()) return;
    this.set({ err: { at: this.S.c, real: performance.now() } });
  }
  reconnect = () => {
    const s = this.S; if (!s.err) return;
    const at = s.err.at, PH = Component.PH;
    let start = at;
    for (const k in PH) { const [a, b] = PH[k]; if (at >= a && at < b) start = a; }
    const secs = ((performance.now() - s.err.real) / 1000).toFixed(1);
    this.set({ c: start, err: null, follow: true, events: [...s.events, { at: start - 0.0005, text: `Reconnected after ${secs}s · retrying from here` }] });
  };
  jump(to) {
    const b = { ...this.init(), prompt: this.S.prompt };
    if (to === 'command') b.c = 6.75;
    else if (to === 'running') b.c = 8.3;
    else if (to === 'approval') b.c = Component.G;
    else if (to === 'done') { b.c = Component.E; b.dec = 'allow'; b.waitT = 6.4; }
    this.set(b);
  }
  startRun = (m) => { const o = typeof m === 'string' ? { text: m } : (m || {}); this.set({ ...this.init(), c: 1.8, prompt: o.text || Component.PROMPT, mode: o.mode || 'direct', deep: !!o.deep, atts: o.atts || [], edited: !!o.edited }); };
  onScroll = () => {
    const el = this.sc; if (!el) return;
    const atBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 24;
    if (atBottom !== this.S.follow) this.set({ follow: atBottom });
  };

  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } },
      Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const h = React.createElement, s = this.S, PH = Component.PH, G = Component.G, E = Component.E;
    const plan = this.props.variant === 'plan';
    const rm = !!this.props.reduceMotion;
    const mk = (sz, sw) => Object.fromEntries(Object.keys(Component.P).map(k => [k, this.ic(k, sz, sw)]));
    const i = mk(14, 1.8), sm = mk(12, 2), xs = mk(10, 2.4), l = mk(16, 1.7);
    const fmt = x => Math.max(0, x).toFixed(1) + 's';
    const fmtW = x => `${Math.floor(x / 60)}:${String(Math.floor(x % 60)).padStart(2, '0')}`;
    const c = s.c, allow = s.dec === 'allow' || s.dec === 'always', denied = s.dec === 'deny';
    const sent = c >= 1.8, waiting = !s.dec && c >= G && !s.err && s.stopped === null;
    const done = allow && c >= E, ended = done || denied || s.stopped !== null;
    const isRun = this.running();
    const paused = this.props.playing === false && !this.props.hold;

    const spin = (col, z = 11) => h('span', { key: 'spin', style: { width: z, height: z, borderRadius: '50%', border: `1.6px solid color-mix(in srgb, ${col} 25%, transparent)`, borderTopColor: col, animation: rm || paused ? 'none' : 'dcSpin .8s linear infinite', display: 'inline-block', boxSizing: 'border-box', flex: 'none' } });
    const dots = (col) => h('span', { key: 'dots', style: { display: 'inline-flex', gap: 2, alignItems: 'center' } }, [0, 1, 2].map(k => h('span', { key: k, style: { width: 3.5, height: 3.5, borderRadius: '50%', background: col, opacity: rm ? 0.7 : undefined, animation: rm ? 'none' : `dcBreathe 1.2s ${k * 0.18}s ease-in-out infinite` } })));
    const caret = h('span', { style: { display: 'inline-block', width: 2, height: '1.05em', background: 'var(--primary-blue)', verticalAlign: '-3px', marginLeft: 2, borderRadius: 1, animation: rm ? 'none' : 'dcBlink 1s steps(1) infinite' } });
    const cursor = h('span', { style: { display: 'inline-block', width: 7, height: 13, background: 'var(--fg-2)', verticalAlign: '-2px', animation: rm ? 'none' : 'dcBlink 1s steps(1) infinite' } });
    const pop = (key, el, col) => h('span', { key, style: { display: 'flex', color: col, animation: rm ? 'none' : 'dcPop 220ms var(--ease-snappy)' } }, el);
    const halo = (col) => rm ? null : h('span', { style: { position: 'absolute', inset: 0, borderRadius: '50%', border: `1.5px solid ${col}`, animation: paused ? 'none' : 'dcHalo 1.6s ease-out infinite', opacity: paused ? 0.4 : undefined } });
    const ring = (size, color, active) => h('div', { style: { position: 'relative', width: size, height: size, display: 'grid', placeItems: 'center', flex: 'none', color } },
      h('div', { style: { position: 'absolute', inset: 0, borderRadius: '50%', border: `1.5px solid ${color}`, opacity: 0.35, animation: active && !rm && !paused ? 'dcPulse 1.6s ease-in-out infinite' : 'none' } }),
      h('div', { style: { position: 'absolute', inset: Math.round(size * 0.14), borderRadius: '50%', border: `1.2px solid ${color}`, opacity: 0.55 } }),
      this.ic('brain', Math.round(size * 0.55), 1.5));

    const phase = (id) => {
      const [a, b] = PH[id];
      if (c < a) return 'future';
      if (c < b) return s.err ? 'fail' : s.stopped !== null ? 'stop' : 'run';
      return 'done';
    };
    const prog = (id) => { const [a, b] = PH[id]; return Math.min(1, Math.max(0, (c - a) / (b - a))); };

    const OUT = ['3.2G  Xcode_26.0.1.xip', '1.1G  Docker.dmg', '412M  Figma-125.2.dmg', '268M  Lecture-recordings', '190M  Q3-Board-Deck.key'];
    const FILES = ['Xcode_26.0.1.xip', 'Docker.dmg', 'Figma-125.2.dmg', 'tax-2025-final.pdf', 'Zoom-6.4.pkg', 'lecture-09.zip', 'Q3-Board-Deck.key', 'invoice-0417.pdf'];
    const D = {
      s1: { icon: 'search', verb: 'Searched files', run: 'Searching files', target: '~/Downloads', meta: '214 scanned · 38 older than 30 days', dur: '1.6s',
        rows: [{ k: 'Kinds', v: 'pdf, dmg, pkg, zip' }, { k: 'Modified', v: 'Before Sep 23, 2026' }, { k: 'Scope', v: '~/Downloads, top level only' }], foot: '38 of 214 items · 6.1 GB', action: 'Show in Finder' },
      s2: { icon: 'terminal', verb: 'Ran', run: 'Running', target: 'du -sh ~/Downloads/* | sort -rh | head -5', mono: true, meta: 'exit 0 · 5 lines · read-only', dur: '2.4s',
        out: OUT.join('\n'), foot: 'exit 0 · cwd ~/Downloads', action: 'Open in Terminal' },
      s2b: { icon: 'lock', verb: 'Checked open files', run: 'Checking open files', target: '38 files', meta: '1 open in Keynote: Q3-Board-Deck.key', dur: '1.0s',
        rows: [{ k: 'Method', v: 'lsof on each file, read-only' }, { k: 'Open', v: 'Q3-Board-Deck.key (Keynote)' }, { k: 'Closed', v: '37 files' }], foot: 'Nothing changed', action: '' },
      s3: { icon: 'move', verb: 'Moved', run: 'Moving', target: '38 files → Archive/2026-10', meta: '38 moved · 0 failed · 1 not verified', dur: '2.4s',
        rows: [{ k: 'From', v: '~/Downloads' }, { k: 'To', v: '~/Documents/Archive/2026-10' }, { k: 'Result', v: '38 moved, 0 failed, 1 not verified' }], foot: 'Recorded in the audit log', action: 'Undo Move' },
    };
    const T = {
      t1: '38 files in Downloads are older than 30 days, 6.1 GB in total. Checking which ones take the most space.',
      t2: "The three largest are installers: Xcode_26.0.1.xip (3.2 GB), Docker.dmg (1.1 GB) and Figma-125.2.dmg (412 MB). I'd move all 38 into ~/Documents/Archive/2026-10 so nothing is lost. First, a quick check that none of them are open.",
      t3: 'Done. All 38 files are in Archive/2026-10, and Downloads went from 9.4 GB to 3.3 GB.',
    };

    const base = { lt: '0px', lb: '0px', ls: 'solid', ns: 'solid', nodeBg: 'var(--input-bg)', nodeStroke: 'var(--glass-stroke)', tone: 'var(--fg-2)', halo: null, pb: '14px',
      isTool: false, isThink: false, isText: false, isEvent: false, isGhost: false, isApprovalPending: false, isApprovalDone: false, isEndDone: false, isEndNote: false, isEndErr: false, expanded: false };
    const out = [];

    if (c >= PH.think[0]) {
      const st = phase('think'), run = st === 'run', e = !!s.exp.think && !run;
      out.push({ ...base, t0: PH.think[0], isThink: true, label: run ? (s.deep ? 'Thinking deeply' : 'Thinking') : st === 'fail' || st === 'stop' ? 'Thinking interrupted' : (s.deep ? 'Thought deeply for 1.7s' : 'Thought for 1.7s'),
        timer: run ? fmt(c - PH.think[0]) : '', hasLive: run, liveText: prog('think') < 0.45 ? 'Reading your request' : 'Planning: find, measure, check, then ask before moving',
        nodeEl: run ? dots('var(--status-thinking)') : pop('b', this.ic('brain', 12, 1.6)), tone: run ? 'var(--status-thinking)' : 'var(--fg-2)',
        nodeStroke: run ? 'color-mix(in srgb, var(--status-thinking) 50%, transparent)' : 'var(--glass-stroke)', halo: run ? halo('var(--status-thinking)') : null,
        chev: run ? null : this.ic(e ? 'chevUp' : 'chevDown', 10, 2.2), expanded: e, toggle: () => this.setState(p => ({ exp: { ...p.exp, think: !p.exp.think } })),
        rows: [{ k: '1', v: 'Find files older than 30 days' }, { k: '2', v: 'Measure what uses the most space' }, { k: '3', v: 'Ask you before moving anything' }, { k: '4', v: 'Move them to ~/Documents/Archive' }] });
    }
    const tool = (id) => {
      const d = D[id], st = phase(id), [a] = PH[id], p = prog(id), run = st === 'run', fail = st === 'fail', stop = st === 'stop';
      const e = !!s.exp[id] && !run;
      const col = run ? 'var(--status-tool-call)' : fail ? 'var(--danger)' : 'var(--fg-2)';
      let liveText = '', hasProg = false, hasTerm = false, termText = '';
      if (run) {
        if (id === 's1') { liveText = `Scanned ${Math.round(214 * p)} of 214 · ${Math.round(38 * p)} matched`; hasProg = true; }
        if (id === 's2') { hasTerm = true; const th = [0.17, 0.33, 0.5, 0.67, 0.8]; termText = OUT.filter((_, k) => p >= th[k]).map(x => '\n' + x).join(''); liveText = 'Streaming output'; }
        if (id === 's2b') { liveText = `Checked ${Math.round(38 * p)} of 38`; hasProg = true; }
        if (id === 's3') { const n = Math.min(38, Math.floor(38 * p) + 1); liveText = `Moving ${n} of 38 · ${FILES[Math.floor(p * 40) % FILES.length]}`; hasProg = true; }
      }
      return { ...base, t0: id === 's3' ? a + 0.001 : a, isTool: true, id, verb: run ? d.run : d.verb, target: d.target,
        tFont: d.mono ? 'var(--font-mono)' : 'inherit', tSize: d.mono ? '11.5px' : 'inherit',
        dur: run ? fmt(c - a) : fail ? 'failed' : stop ? 'stopped' : d.dur,
        meta: run ? liveText : fail ? 'Agent host stopped responding' : stop ? 'Stopped by you · cancelled' : d.meta,
        metaColor: fail ? 'color-mix(in srgb, var(--danger) 75%, var(--fg-1))' : 'var(--fg-2)',
        hasLive: run && (hasProg || hasTerm), hasProg, pct: Math.round(p * 100) + '%', hasTerm, termCmd: '$ ' + d.target, termText, cursor,
        nodeEl: run ? spin(col) : fail ? pop('f', this.ic('x', 11, 2.4)) : stop ? pop('st', this.ic('x', 11, 2.4)) : pop('d', this.ic(d.icon, 11, 2)),
        tone: col, nodeStroke: run ? 'color-mix(in srgb, var(--status-tool-call) 55%, transparent)' : fail ? 'color-mix(in srgb, var(--danger) 50%, transparent)' : 'var(--glass-stroke)',
        halo: run ? halo('var(--status-tool-call)') : null,
        expanded: e, toggle: () => this.setState(q => ({ exp: { ...q.exp, [id]: !q.exp[id] } })),
        rows: d.rows || [], hasOut: !!d.out, out: d.out, foot: d.foot, action: d.action };
    };
    const text = (id) => {
      const st = phase(id), [a] = PH[id], full = T[id], streaming = st === 'run';
      return { ...base, t0: a, isText: true, text: streaming || st === 'fail' || st === 'stop' ? full.slice(0, Math.floor(full.length * prog(id))) : full, caret: streaming ? caret : null,
        nodeEl: h('span', { style: { width: 5, height: 5, borderRadius: '50%', background: streaming ? 'var(--status-streaming)' : 'var(--fg-3)' } }), nodeStroke: 'transparent', nodeBg: 'transparent' };
    };
    if (c >= PH.s1[0]) out.push(tool('s1'));
    if (c >= PH.t1[0]) out.push(text('t1'));
    if (c >= PH.s2[0]) out.push(tool('s2'));
    if (c >= PH.t2[0]) out.push(text('t2'));
    if (c >= PH.s2b[0]) out.push(tool('s2b'));
    if (c >= G && (s.dec || waiting)) {
      if (waiting) out.push({ ...base, t0: G, isApprovalPending: true, nodeEl: this.ic('move', 11, 2), tone: 'color-mix(in srgb, var(--warning) 72%, var(--fg-1))',
        nodeStroke: 'color-mix(in srgb, var(--warning) 60%, transparent)', nodeBg: 'color-mix(in srgb, var(--warning) 14%, var(--input-bg))', halo: halo('var(--warning)') });
      else out.push({ ...base, t0: G, isApprovalDone: true, label: denied ? 'Denied' : s.dec === 'always' ? 'Always allowed' : 'Approved once', timer: 'after ' + fmtW(s.waitT),
        nodeEl: denied ? pop('dn', this.ic('x', 11, 2.4)) : pop('ok', this.ic('check', 11, 2.6)), tone: denied ? 'var(--fg-2)' : 'var(--success)' });
    }
    if (allow && c >= PH.s3[0]) out.push(tool('s3'));
    if (allow && c >= PH.t3[0]) out.push(text('t3'));
    if (done) out.push({ ...base, t0: 99, isEndDone: true, timer: fmtW(s.waitT), nodeEl: pop('e', this.ic('checkCircle', 13, 2)), tone: 'var(--success)', nodeStroke: 'color-mix(in srgb, var(--success) 50%, transparent)', nodeBg: 'color-mix(in srgb, var(--success) 12%, var(--input-bg))' });
    if (denied) out.push({ ...base, t0: 99, isEndNote: true, label: 'Stopped', text: 'Okay, nothing was moved. Downloads is unchanged at 9.4 GB.', nodeEl: this.ic('x', 11, 2.4) });
    if (s.stopped !== null) out.push({ ...base, t0: 99, isEndNote: true, label: 'Stopped by you', text: 'The current step was cancelled before it finished, and nothing on disk changed.', nodeEl: this.ic('x', 11, 2.4) });
    if (s.err) out.push({ ...base, t0: 99, isEndErr: true, text: 'The agent host stopped responding. Nothing on disk changed. Retrying picks up at the step that was interrupted.', nodeEl: pop('er', this.ic('alert', 12, 2)), tone: 'var(--danger)', nodeStroke: 'color-mix(in srgb, var(--danger) 50%, transparent)', nodeBg: 'color-mix(in srgb, var(--danger) 10%, var(--input-bg))' });
    s.events.forEach(ev => out.push({ ...base, t0: ev.at, isEvent: true, text: ev.text, nodeEl: this.ic(ev.icon || 'refresh', 10, 2.2), tone: ev.icon === 'pencil' ? 'color-mix(in srgb, var(--primary-blue) 75%, var(--fg-1))' : 'var(--fg-2)', nodeStroke: ev.icon === 'pencil' ? 'color-mix(in srgb, var(--primary-blue) 45%, transparent)' : 'var(--glass-stroke)', pb: '8px' }));
    out.sort((a, b) => a.t0 - b.t0);

    let stepNow = 0, stepTotal = c >= 9.0 ? 6 : 5;
    if (plan && c >= PH.think[1]) {
      const P = [
        { id: 's1', text: 'Find files older than 30 days', started: c >= PH.s1[0] },
        { id: 's2', text: 'Measure what uses the most space', started: c >= PH.s2[0] },
        { id: 's2b', text: 'Check none of them are open', started: c >= PH.s2b[0], added: 9.0 },
        { id: 'gate', text: 'Ask you before moving anything', started: c >= G },
        { id: 's3', text: 'Move them to ~/Documents/Archive', started: allow && c >= PH.s3[0] },
        { id: 'end', text: 'Write a receipt', started: done },
      ].filter(x => !x.added || c >= x.added);
      stepNow = P.filter(x => x.started).length;
      const skipped = denied || s.stopped !== null;
      P.forEach((g, k) => {
        if (g.started) return;
        const fresh = g.added && c - g.added < 2.6;
        out.push({ ...base, t0: 200 + k, isGhost: true, text: g.text, ls: 'dashed', ns: 'dashed', pb: '6px', nodeBg: 'transparent',
          nodeStroke: fresh ? 'color-mix(in srgb, var(--primary-blue) 60%, transparent)' : 'var(--glass-stroke)',
          nodeEl: h('span', { style: { font: '600 9.5px/1 var(--font-mono)', color: fresh ? 'var(--primary-blue)' : 'var(--fg-2)' } }, String(k + 1)),
          gColor: skipped ? 'var(--fg-3)' : fresh ? 'var(--fg-1)' : 'var(--fg-2)', deco: skipped ? 'line-through' : 'none',
          gAnim: fresh && !rm ? 'dcTint 2.6s ease-out forwards' : 'none',
          hasTag: fresh || skipped || (g.id === 'gate' && !skipped), tag: skipped ? 'Skipped' : fresh ? 'Added' : 'Needs you',
          tagBg: skipped ? 'color-mix(in srgb, var(--fg-1) 6%, transparent)' : fresh ? 'color-mix(in srgb, var(--primary-blue) 14%, transparent)' : 'color-mix(in srgb, var(--warning) 14%, transparent)',
          tagFg: skipped ? 'var(--fg-2)' : fresh ? 'color-mix(in srgb, var(--primary-blue) 80%, var(--fg-1))' : 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))' });
      });
    }
    if (out.length) { out[0].lt = '15px'; const last = out[out.length - 1]; last.lb = 'calc(100% - 15px)'; last.pb = last.isGhost ? '2px' : '4px'; }
    out.forEach((it, k) => { const nx = out[k + 1]; if (nx && nx.isGhost) it.ls = 'dashed'; });

    const tone = { idle: 'var(--status-idle)', think: 'var(--status-thinking)', tool: 'var(--status-tool-call)', stream: 'var(--status-streaming)', wait: 'var(--warning)', ok: 'var(--status-complete)', err: 'var(--danger)' };
    let st = { label: 'Ready', color: tone.idle, timer: '' };
    if (sent) {
      if (s.err) st = { label: 'Disconnected', color: tone.err, timer: '' };
      else if (s.stopped !== null) st = { label: 'Stopped by you', color: tone.idle, timer: '' };
      else if (denied) st = { label: 'Stopped · you denied 1 action', color: tone.idle, timer: '' };
      else if (done) st = { label: 'Done', color: tone.ok, timer: '13.8s' };
      else if (waiting) st = { label: 'Waiting for you', color: tone.wait, timer: fmtW(s.waitT) };
      else {
        const cur = Object.keys(PH).find(k => c >= PH[k][0] && c < PH[k][1]) || 'think';
        const L = { think: ['Thinking', tone.think], s1: ['Searching files', tone.tool], t1: ['Writing', tone.stream], s2: ['Running command', tone.tool], t2: ['Writing', tone.stream], s2b: ['Checking open files', tone.tool], s3: ['Moving files', tone.tool], t3: ['Writing', tone.stream] }[cur];
        st = { label: L[0], color: L[1], timer: fmt(c - 1.8 - (c > G ? 0 : 0)) };
        if (paused) st.label += ' · Paused';
      }
      if (plan && stepNow > 0 && !ended && !s.err) st.timer = `${Math.min(stepNow, stepTotal)}/${stepTotal}` + (st.timer ? ' · ' + st.timer : '');
    }
    const ringColor = st.color;
    const conn = s.err ? { color: 'var(--danger)', label: 'Disconnected' } : { color: 'var(--success)', label: 'Connected' };

    const typing = !sent && !s.prompt && c > 0.2;
    const draftVal = typing ? Component.PROMPT.slice(0, Math.floor(Component.PROMPT.length * Math.min(1, (c - 0.2) / 1.4))) : s.draft;
    const hr = new Date().getHours();
    const sugg = [['search', "What's using the most space in Downloads?"], ['file', 'Summarize the newest PDF on my Desktop'], ['terminal', 'Run the tests in ~/Code/ledger and explain failures'], ['globe', "Read this week's macOS release notes"]];
    const hasDraft = !!(draftVal && draftVal.trim());
    const showPill = sent && !s.follow && (isRun || waiting);

    return {
      i, s: sm, xs, l, anim: rm ? 'none' : 'dcRise 260ms var(--ease-smooth)',
      ringHeader: ring(28, ringColor, isRun || waiting),
      ringBig: ring(48, 'var(--primary-blue)', false),
      title: sent ? 'Clean up Downloads' : 'New Session',
      st, conn,
      hasCtx: sent, noCtx: !sent, ctxShort: sent ? (s.atts.length ? s.atts[0].label + (s.atts.length > 1 ? ' +' + (s.atts.length - 1) : '') : 'Downloads') : 'No context',
      popOpen: s.pop, togglePop: () => this.setState(p => ({ pop: !p.pop })),
      isEmpty: !sent, notEmpty: sent,
      greeting: hr < 12 ? 'Good morning' : hr < 18 ? 'Good afternoon' : 'Good evening',
      suggestions: sugg.map(([n, t]) => ({ iconEl: this.ic(n, 14, 1.8), text: t, on: () => this.startRun(t) })),
      userText: s.prompt || Component.PROMPT,
      items: out, waitText: fmtW(s.waitT),
      cardRef: this.cardRef, scrollRef: this.scrollRef, onScroll: this.onScroll,
      allow: () => this.set({ dec: 'allow', follow: true }), allowAlways: () => this.set({ dec: 'always', follow: true }),
      deny: () => this.set({ dec: 'deny', follow: true }),
      stop: () => this.set({ stopped: c, follow: true }), reconnect: this.reconnect,
      showPill, pill: waiting ? { text: '1 action waiting for you', dot: 'var(--warning)', stroke: 'color-mix(in srgb, var(--warning) 50%, transparent)' } : { text: 'Jump to Live', dot: 'var(--status-tool-call)', stroke: 'var(--glass-stroke)' },
      jumpLive: () => { this.set({ follow: true }); const el = this.sc; if (el) el.scrollTo({ top: el.scrollHeight, behavior: rm ? 'auto' : 'smooth' }); },
      isRunning: isRun, notRunning: !isRun,
      agentState: !sent ? 'idle' : s.err ? 'error' : waiting ? 'waiting' : isRun ? 'running' : done ? 'done' : 'idle',
      ghost: typing ? draftVal : '', rmProp: rm,
      onComposerSend: (m) => this.startRun(m),
      onCorrection: (t) => { const q = this.S; this.set({ follow: true, events: [...q.events, { at: q.c + 0.0002, icon: 'pencil', text: 'You: “' + t + '” · ' + (waiting ? 'the agent revises before asking again' : 'applies from the next step') }] }); },
      um: (() => { const MM = { plan: ['Plan', 'list', 'var(--status-tool-call)'], teacher: ['Teacher', 'book', 'var(--status-streaming)'] }[s.mode]; return {
        hasMode: !!MM, mode: MM ? MM[0] : '', modeIcon: MM ? this.ic(MM[1], 9, 2.4) : null, modeBg: MM ? 'color-mix(in srgb, ' + MM[2] + ' 12%, transparent)' : 'transparent', modeFg: MM ? 'color-mix(in srgb, ' + MM[2] + ' 72%, var(--fg-1))' : 'inherit',
        deep: !!s.deep, deepIcon: this.ic('brain', 9, 2.2), hasAtt: s.atts.length > 0, attIcon: this.ic('file', 9, 2.2), att: s.atts.length ? s.atts.length + (s.atts.length > 1 ? ' attachments' : ' attachment') : '',
        time: s.edited ? 'Edited · just now' : s.prompt && s.prompt !== Component.PROMPT ? 'Just now' : 'Today 9:41' }; })(),
      draftVal, onDraft: (e) => this.setState({ draft: e.target.value }),
      onKey: (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); if (!isRun && hasDraft) this.startRun(draftVal.trim()); } },
      send: () => { if (hasDraft) this.startRun(draftVal.trim()); },
      sendBg: hasDraft ? 'var(--primary-blue)' : 'color-mix(in srgb, var(--fg-1) 8%, transparent)', sendFg: hasDraft ? '#fff' : 'var(--fg-3)',
      placeholder: waiting ? 'Reply, or tell it what to change…' : isRun ? 'Add a correction…' : 'Ask me anything…',
      hintLeft: isRun ? '⌘. Stop' : '⌘K All Actions',
    };
  }
}
```
