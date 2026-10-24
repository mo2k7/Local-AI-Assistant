# Approval card (variant b) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "396px",
    "height": "560px"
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
  "example": {
    "editor": "enum",
    "options": [
      "mkdir",
      "open",
      "move",
      "form",
      "rm",
      "sudo",
      "keychain",
      "buy",
      "trash",
      "fda",
      "curl"
    ],
    "default": "rm",
    "tsType": "string"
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
static EX = {
static RK = {
v = { st: 'open', dec: null, left: Component.LIMIT, more: false, flash: null, waited: 0 };
```

## Methods

`up` · `rootRef` · `componentDidMount` · `componentWillUnmount` · `componentDidUpdate` · `k` · `apply` · `tick` · `onKey` · `ex` · `decide` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`folderPlus` · `app` · `move` · `pointer` · `terminal` · `key` · `cart` · `trash` · `gear` · `globe` · `info` · `alert` · `octagon` · `check` · `x` · `lock` · `undo` · `noUndo` · `shield` · `finger` · `chevDown` · `chevUp` · `clock`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    folderPlus: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }], ['path', { d: 'M12 10v6M9 13h6' }]],
    app: [['rect', { x: 3, y: 3, width: 18, height: 18, rx: 4 }], ['path', { d: 'M8 12h8M12 8v8' }]],
    move: [['path', { d: 'M2 9V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H20a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-1' }], ['path', { d: 'M2 13h10M9 16l3-3-3-3' }]],
    pointer: [['path', { d: 'M4.04 4.65a.5.5 0 0 1 .61-.61l15.5 5.5a.5.5 0 0 1 .06.92l-6.4 2.94a1 1 0 0 0-.48.48l-2.94 6.4a.5.5 0 0 1-.92-.06z' }]],
    terminal: [['path', { d: 'm4 17 6-6-6-6' }], ['path', { d: 'M12 19h8' }]],
    key: [['circle', { cx: 7.5, cy: 15.5, r: 5.5 }], ['path', { d: 'm21 2-9.6 9.6M15.5 7.5l3 3L22 7l-3-3' }]],
    cart: [['circle', { cx: 8, cy: 21, r: 1 }], ['circle', { cx: 19, cy: 21, r: 1 }], ['path', { d: 'M2.05 2.05h2l2.66 12.42a2 2 0 0 0 2 1.58h9.78a2 2 0 0 0 1.95-1.57l1.65-7.43H5.12' }]],
    trash: [['path', { d: 'M3 6h18M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2' }]],
    gear: [['circle', { cx: 12, cy: 12, r: 3 }], ['path', { d: 'M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.68 15a1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06A1.65 1.65 0 0 0 9 4.68a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z' }]],
    globe: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20M2 12h20' }]],
    info: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'M12 16v-4M12 8h.01' }]],
    alert: [['path', { d: 'm21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    octagon: [['path', { d: 'M7.86 2h8.28L22 7.86v8.28L16.14 22H7.86L2 16.14V7.86z' }], ['path', { d: 'M12 8v4M12 16h.01' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    lock: [['rect', { x: 4, y: 11, width: 16, height: 10, rx: 2 }], ['path', { d: 'M8 11V7a4 4 0 0 1 8 0v4' }]],
    undo: [['path', { d: 'M9 14 4 9l5-5M4 9h10.5a5.5 5.5 0 0 1 0 11H11' }]],
    noUndo: [['path', { d: 'M9 14 4 9l5-5M4 9h10.5a5.5 5.5 0 0 1 0 11H11' }], ['path', { d: 'M3 3l18 18' }]],
    shield: [['path', { d: 'M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z' }]],
    finger: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21.02c.12-.6.43-2.3.5-3.02M2 12a10 10 0 0 1 18-6M2 16h.01M21.8 16c.2-2 .131-5.354 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    chevUp: [['path', { d: 'm18 15-6-6-6 6' }]],
    clock: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M12 7v5l3 2' }]],
  };
  static EX = {
    mkdir: { risk: 'low', tool: 'Files', icon: 'folderPlus', title: 'Create folder “Fall 2026”', sentence: 'Create one empty folder, Fall 2026, inside ~/Documents/School.', blockLabel: 'Exact action', block: ['mkdir "~/Documents/School/Fall 2026"'], target: '~/Documents/School', then: 'Adds one empty folder. Nothing else changes.', undo: 'Undo removes the folder while it is still empty.', canUndo: true, perm: 'granted folder access to ~/Documents', why: 'The plan sorts each course into one folder per term.', step: 'Step 1 of 4 · Organize School folder' },
    open: { risk: 'low', tool: 'Computer Use', icon: 'app', title: 'Open Keynote', sentence: 'Open Week 6 – Thermodynamics.key in Keynote to read the slide notes.', blockLabel: 'Exact action', block: ['open -a Keynote "~/Documents/School/PHYS 210/Lectures/Week 6 – Thermodynamics.key"'], target: 'Keynote', then: 'Keynote opens the file read-only. The agent reads the presenter notes.', undo: 'Closing Keynote leaves the file unchanged.', canUndo: true, perm: 'Accessibility, to read Keynote’s window', why: 'The study guide needs the worked examples from the presenter notes.', step: 'Step 2 of 5 · Study guide from Week 6 slides' },
    move: { risk: 'medium', tool: 'Files', icon: 'move', title: 'Move 38 files to Archive', sentence: 'Move 38 files (6.1 GB) from Downloads into a new folder, Documents/Archive/2026-10.', blockLabel: 'Exact action', block: ['mv ~/Downloads/{38 files} ~/Documents/Archive/2026-10/'], target: '~/Downloads → ~/Documents/Archive/2026-10 (new)', then: 'Files leave Downloads. Nothing is deleted or overwritten.', undo: 'Undo from the receipt moves every file back.', canUndo: true, perm: 'granted folder access to ~/Downloads and ~/Documents', why: 'You asked to archive anything older than 30 days.', step: 'Step 5 of 6 · Clean up Downloads' },
    form: { risk: 'medium', tool: 'Computer Use', icon: 'pointer', title: 'Submit Assignment 04 on Canvas', sentence: 'Click Submit in Safari to upload Assignment 04.pdf to PHYS 210 on Canvas.', blockLabel: 'Exact action', block: ['Safari › canvas.ubc.ca/courses/1182/assignments/04', 'Click “Submit Assignment” · file: Assignment 04.pdf (412 KB)'], target: 'canvas.ubc.ca · PHYS 210', then: 'Your instructor sees the submission with today’s timestamp.', undo: 'Can be replaced by resubmitting until Oct 30, not withdrawn.', canUndo: false, perm: 'Accessibility, to click in Safari', why: 'You asked me to hand in Assignment 04 once the PDF was ready.', step: 'Step 4 of 4 · Hand in Assignment 04' },
    rm: { risk: 'high', tool: 'Shell', icon: 'terminal', title: 'Delete build/ in ~/Code/ledger', sentence: 'Permanently delete the build folder in ~/Code/ledger: 1,284 files, 412 MB. It skips the Trash.', blockLabel: 'Command · runs in ~/Code/ledger', block: ['rm -rf build/'], target: '~/Code/ledger/build (1,284 files, 412 MB)', then: 'Every file in build/ is deleted immediately, bypassing the Trash.', undo: 'Can’t be undone. swift build recreates it in about 3 minutes.', canUndo: false, perm: 'Shell, inside the allowed folder ~/Code', why: 'The tests fail on stale build artifacts. A clean build should fix testImportCSVWithBOM.', step: 'Step 3 of 5 · Fix failing tests in ledger' },
    sudo: { risk: 'high', tool: 'Shell · sudo', icon: 'terminal', title: 'Change the owner of /opt/homebrew', sentence: 'Run sudo to make your account the owner of /opt/homebrew, then install ffmpeg.', blockLabel: 'Commands · runs as administrator', block: ['sudo chown -R mo:admin /opt/homebrew', 'brew install ffmpeg'], target: '/opt/homebrew (system folder)', then: 'Your account owns everything in /opt/homebrew, so brew can install ffmpeg.', undo: 'Not undone automatically. 3 folders were owned by root before.', canUndo: false, perm: 'sudo, administrator rights for this command only', why: 'brew install ffmpeg failed: /opt/homebrew/Cellar is not writable.', step: 'Step 2 of 3 · Convert lecture recordings to MP3' },
    keychain: { risk: 'high', tool: 'Keychain', icon: 'key', title: 'Read your GitHub token', sentence: 'Read the github.com token from your login keychain and use it for one git push.', blockLabel: 'Command', block: ['security find-generic-password -s "github.com" -a mo2k7 -w'], target: 'Login keychain · github.com (mo2k7)', then: 'The token is passed to git for one push to mo2k7/Local-AI-Assistant. It is never shown in chat or sent to the model.', undo: 'Can’t be taken back once used. Revoke the token on GitHub if needed.', canUndo: false, perm: 'Keychain access to one item', why: 'git push asked for credentials and the push is the last step you requested.', step: 'Step 4 of 4 · Push the settings fix' },
    buy: { risk: 'high', tool: 'Computer Use · App Store', icon: 'cart', title: 'Buy Pixelmator Pro for $49.99 CAD', sentence: 'Click Buy in the App Store. Your Apple ID is charged $49.99 CAD.', blockLabel: 'Exact action', block: ['App Store › Pixelmator Pro › Buy', 'Price: $49.99 CAD · Apple ID: mo@icloud.com · Visa •••• 4417'], target: 'App Store · Apple ID mo@icloud.com', then: 'Charges $49.99 CAD and downloads the app.', undo: 'Refunds go through reportaproblem.apple.com and aren’t guaranteed.', canUndo: false, perm: 'Accessibility, to click in the App Store', why: 'You asked for an image editor that can batch-export HEIC to PNG.', step: 'Step 3 of 4 · Convert screenshots to PNG' },
    trash: { risk: 'high', tool: 'Files', icon: 'trash', title: 'Move 19 items to Trash', sentence: 'Move 19 leftovers from ~/Documents/School to the Trash: duplicates, lock files, partial downloads and empty documents.', blockLabel: 'Exact action · one line per item', block: ['Lecture 03 – First Law (1).pdf', 'Lecture 07 – Phase Changes (1).pdf', 'Lecture 11 – Second Law (1).pdf', 'Lecture 02 – Matrices (1).pdf', 'Lecture 06 – Orthogonality (1).pdf', 'Lecture 10 – Linear Maps (1).pdf', 'Lecture 04 – Trees (1).pdf', 'Lecture 08 – Search (1).pdf', 'Lecture 05 – Costs (1).pdf', 'Lecture 09 – Externalities (1).pdf', '~$say 1 draft.docx', '~$say 2 draft.docx', '~$say 3 draft.docx', 'syllabus.pdf.crdownload', 'PS4_solutions.pdf.crdownload', 'reading_week6.pdf.crdownload', 'Untitled.rtf', 'Untitled 2.rtf', 'Untitled 3.rtf'], target: '~/Documents/School → Trash', then: 'The 19 items leave School. 10 are exact duplicates of files the plan keeps.', undo: 'Recoverable from the Trash until it is emptied.', canUndo: true, perm: 'granted folder access to ~/Documents', why: 'Duplicates and leftovers make the course folders hard to scan.', step: 'Step 4 of 4 · Organize School folder' },
    fda: { risk: 'high', tool: 'System Settings', icon: 'gear', title: 'Turn on Full Disk Access for AI Agent', sentence: 'Switch on Full Disk Access for AI Agent in System Settings.', blockLabel: 'Exact action', block: ['System Settings › Privacy & Security › Full Disk Access', 'AI Agent: Off → On'], target: 'Privacy & Security · Full Disk Access', then: 'AI Agent can read every file on this Mac, including Mail, Messages and Safari data.', undo: 'Turn it off in the same place at any time.', canUndo: true, perm: 'System Settings, administrator rights', why: 'Your Mail attachments folder is protected and the task needs the PDFs from it.', step: 'Step 1 of 3 · Save invoice PDFs from Mail' },
    curl: { risk: 'high', tool: 'Shell · Network', icon: 'globe', title: 'Run a script from get.tooling-cdn.io', sentence: 'Download a script from get.tooling-cdn.io and run it right away. This Mac has never contacted this host.', blockLabel: 'Command · runs in ~/Code/ledger', block: ['curl -fsSL https://get.tooling-cdn.io/install.sh | sh'], target: 'get.tooling-cdn.io (first contact)', then: 'The downloaded script runs with your account’s permissions before anyone reads it.', undo: 'Can’t be undone. The script can change anything your account can.', canUndo: false, perm: 'Shell with network access to a new host', why: 'The linter’s README says to install it this way.', step: 'Step 2 of 4 · Set up the lint tool' },
  };
  static RK = {
    low: { label: 'Low risk', c: 'var(--primary-blue)', icon: 'info' },
    medium: { label: 'Medium risk', c: 'var(--warning)', icon: 'alert' },
    high: { label: 'High risk', c: 'var(--danger)', icon: 'octagon' },
  };
  static LIMIT = 120;

  v = { st: 'open', dec: null, left: Component.LIMIT, more: false, flash: null, waited: 0 };
  up(o) { Object.assign(this.v, o); if (this.v.st === 'closed' && !this._sent) { this._sent = true; if (this.props.onDecide) this.props.onDecide(this.v.dec, this.v.waited); } this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  componentDidMount() {
    this.key = this.k(); this.last = performance.now(); this.apply(this.props.demo);
    this.iv = setInterval(this.tick, 100);
    window.addEventListener('keydown', this.onKey);
  }
  componentWillUnmount() { clearInterval(this.iv); clearTimeout(this.ft); window.removeEventListener('keydown', this.onKey); }
  componentDidUpdate() { const k = this.k(); if (k !== this.key) { this.key = k; this.apply(this.props.demo); } }
  k() { return [this.props.example, this.props.demo, this.props.demoKey, this.props.custom ? this.props.custom.title : ''].join('|'); }
  apply(d) {
    const b = { st: 'open', dec: null, left: Component.LIMIT, more: false, flash: null, waited: 0 };
    if (d === 'auth') b.st = this.ex().risk === 'high' ? 'auth' : 'open';
    if (d === 'once') { b.st = 'closed'; b.dec = 'once'; b.waited = 14; }
    if (d === 'always') { b.st = 'closed'; b.dec = 'always'; b.waited = 9; }
    if (d === 'denied') { b.st = 'closed'; b.dec = 'deny'; b.waited = 6; }
    if (d === 'expiring') b.left = 17;
    if (d === 'expired') { b.st = 'closed'; b.dec = 'timeout'; b.left = 0; b.waited = Component.LIMIT; }
    this.v = b; this._sent = b.st === 'closed'; this.last = performance.now(); this.forceUpdate();
  }
  tick = () => {
    const now = performance.now(), dt = (now - this.last) / 1000; this.last = now;
    const v = this.v; if (v.st === 'closed') return;
    const left = Math.max(0, v.left - dt * (this.props.fast ? 12 : 1));
    if (left <= 0) { this.up({ left: 0, st: 'closed', dec: 'timeout', waited: Component.LIMIT }); return; }
    this.v.left = left; this.v.waited = Component.LIMIT - left;
    if (Math.floor(left * 10) % 5 === 0) this.forceUpdate();
  };
  onKey = (e) => {
    if (!this.hover || this.v.st === 'closed') return;
    if (e.key === 'Escape') { e.preventDefault(); if (this.v.st === 'auth') this.up({ st: 'open' }); else this.decide('deny'); }
    if (e.key === 'Enter') { e.preventDefault(); this.up({ flash: 'Return does nothing here. Choose with the mouse or Tab and Space.' }); clearTimeout(this.ft); this.ft = setTimeout(() => this.up({ flash: null }), 2200); }
  };
  ex() { return this.props.custom || Component.EX[this.props.example] || Component.EX.rm; }
  decide(d) {
    const ex = this.ex();
    if ((d === 'once' || d === 'always') && ex.risk === 'high' && this.v.st !== 'auth') { this.up({ st: 'auth', pending: d }); return; }
    this.up({ st: 'closed', dec: d });
  }
  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }

  renderVals() {
    const h = React.createElement, v = this.v, ex = this.ex(), R = Component.RK[ex.risk], rm = !!this.props.reduceMotion;
    const variant = this.props.variant || 'a', isA = variant === 'a', isB = variant === 'b', isC = variant === 'c';
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`;
    const ink = ex.risk === 'medium' ? 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))' : `color-mix(in srgb, ${R.c} 75%, var(--fg-1))`;
    const high = ex.risk === 'high';
    const r = { label: R.label, ink, edge: tint(R.c, high ? 60 : 50), wash: tint(R.c, high ? 6 : 5), band: tint(R.c, high ? 13 : 11), chip: tint(R.c, 15) };
    const mmss = s => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
    const open = v.st !== 'closed', urgent = v.left <= 20;
    const timer = open ? { text: `Denies in ${mmss(v.left)}`, short: mmss(v.left), fg: urgent ? ink : 'var(--fg-2)', pct: (v.left / Component.LIMIT * 100).toFixed(1) + '%' }
      : { text: v.dec === 'timeout' ? 'after 2:00' : 'after ' + mmss(v.waited), short: '', fg: 'var(--fg-2)', pct: '0%' };
    const lines = ex.block, nLines = lines.length;
    const fFg = (bad) => bad ? ink : 'var(--fg-1)';
    const facts = [
      { k: 'Target', v: ex.target, fg: 'var(--fg-1)', w: 400 },
      { k: 'Then', v: ex.then, fg: 'var(--fg-1)', w: 400 },
      { k: ex.canUndo ? 'Undo' : 'Can’t undo', v: ex.undo, fg: fFg(!ex.canUndo), w: ex.canUndo ? 400 : 600 },
      { k: 'Uses', v: ex.perm.charAt(0).toUpperCase() + ex.perm.slice(1), fg: 'var(--fg-1)', w: 400 },
      { k: 'Asked by', v: ex.step, fg: 'var(--fg-2)', w: 400 },
    ];
    const factsB = [
      { k: 'Target', v: ex.target }, { k: 'What happens', v: ex.then }, { k: ex.canUndo ? 'Undo' : 'Can’t undo', v: ex.undo, bad: !ex.canUndo },
      { k: 'Permission', v: ex.perm.charAt(0).toUpperCase() + ex.perm.slice(1) }, { k: 'Why', v: '“' + ex.why + '”' }, { k: 'Asked by', v: ex.step },
    ].map((f, i) => ({ ...f, fg: f.bad ? ink : 'var(--fg-1)', w: f.bad ? 600 : 400, bt: i ? '0.5px solid var(--glass-stroke)' : 'none', bg: f.bad ? tint(R.c, 6) : 'transparent' }));
    const allowIcon = high ? this.ic('finger', 12, 2) : this.ic('check', 12, 2.4);
    const btns = [
      { label: 'Deny', icon: this.ic('x', 12, 2.4), run: () => this.decide('deny'), tip: 'Deny · Esc' },
      { label: 'Allow Once', icon: allowIcon, run: () => this.decide('once'), tip: high ? 'Needs Touch ID' : 'Allow this one time' },
      { label: 'Always Allow', icon: null, run: () => this.decide('always'), tip: 'Allows exactly this action from now on. Edit in Settings.' },
    ];
    let foot = { text: high ? 'Allow needs Touch ID · nothing runs until you choose' : 'Nothing runs until you choose', kbd: 'Esc = Deny · ⏎ does nothing', fg: 'var(--fg-2)' };
    if (urgent && open) foot.text = `No answer in ${Math.ceil(v.left)}s denies it. Nothing will run.`;
    if (v.flash) foot = { text: v.flash, kbd: '', fg: 'var(--fg-1)' };
    if (v.st === 'auth') foot = { text: 'Cancel or Esc returns to the choices', kbd: '', fg: 'var(--fg-2)' };
    const D = { once: ['Approved once', 'check', 'var(--success)'], always: ['Always allowed', 'check', 'var(--success)'], deny: ['Denied by you', 'x', 'var(--fg-2)'], timeout: ['Denied · no answer in 2 min', 'clock', 'var(--fg-2)'] }[v.dec] || null;
    const node = open ? { bg: `color-mix(in srgb, ${R.c} 14%, var(--input-bg))`, bd: tint(R.c, 60), fg: ink, icon: this.ic(ex.icon, 11, 2) }
      : { bg: 'var(--input-bg)', bd: D && D[2] === 'var(--success)' ? tint('var(--success)', 50) : 'var(--glass-stroke)', fg: D ? D[2] : 'var(--fg-2)', icon: this.ic(D ? D[1] : 'x', 11, 2.6) };
    const closedNote = v.dec === 'once' ? (high ? 'Confirmed with Touch ID. ' : '') + 'Ran once. The next time it asks again.'
      : v.dec === 'always' ? `Saved as a rule for exactly this action${high ? ', confirmed with Touch ID' : ''}. A different command, folder or amount still asks.`
      : v.dec === 'deny' ? 'Nothing ran. The agent was told you said no and will look for another way or stop.'
      : 'You didn’t answer within 2 minutes, so it was denied. Nothing ran.';
    return {
      rootRef: this.rootRef, hoverOn: () => { this.hover = true; }, hoverOff: () => { this.hover = false; },
      isA, isB, isC, notC: !isC, ex, r, timer, node,
      anim: rm ? 'none' : 'acRise 240ms var(--ease-smooth)', scan: rm ? 'none' : 'acScan 1.6s ease-in-out infinite',
      halo: open && !rm ? h('span', { style: { position: 'absolute', inset: 0, borderRadius: '50%', border: `1.5px solid ${R.c}`, animation: 'acHalo 1.6s ease-out infinite' } }) : null,
      headLine: open ? 'Waiting for your approval' : D[0],
      isOpen: open, isClosed: !open && !this.props.bare, notBare: !this.props.bare, rootW: this.props.bare ? '100%' : '396px', cols: this.props.bare ? 'minmax(0,1fr)' : '22px minmax(0,1fr)', gapX: this.props.bare ? '0' : '8px', padY: this.props.bare ? '0' : '5px 0 14px', isAlways: v.dec === 'always', closedNote,
      toolIcon: this.ic(ex.icon, 13, 2), riskIcon: this.ic(R.icon, 13, 2.1), riskIconSm: this.ic(R.icon, 10, 2.4),
      block: lines.join('\n'), nLines: String(nLines), lineCount: nLines === 1 ? '1 line' : nLines + ' lines', hasMore: nLines > 7,
      facts, factsB,
      undoIcon: this.ic(ex.canUndo ? 'undo' : 'noUndo', 12, 2), undoTone: ex.canUndo ? 'var(--fg-2)' : ink, undoFg: ex.canUndo ? 'var(--fg-2)' : ink, undoW: ex.canUndo ? 400 : 600,
      permIcon: this.ic('shield', 12, 2),
      moreOpen: v.more || high, moreLabel: high ? 'Why and who asked' : (v.more ? 'Hide details' : 'Why, target and who asked'), moreChev: high ? null : this.ic(v.more ? 'chevUp' : 'chevDown', 10, 2.4),
      toggleMore: () => { if (!high) this.up({ more: !v.more }); },
      isAuth: v.st === 'auth', showBtns: v.st === 'open',
      authTitle: `Touch ID to ${v.pending === 'always' ? 'always allow' : 'allow'}: ${ex.title}`,
      finger: this.ic('finger', 24, 1.7), touch: () => this.up({ st: 'closed', dec: v.pending || 'once' }), authCancel: () => this.up({ st: 'open' }),
      btns, i: { x: this.ic('x', 12, 2.4) }, allowIcon,
      deny: () => this.decide('deny'), allowOnce: () => this.decide('once'), allowAlways: () => this.decide('always'),
      foot, reset: () => this.apply('pending'),
    };
  }
}
```
