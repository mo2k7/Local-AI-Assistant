# First run (variant a) — logic and state

## Props (prototype contract)

```json
{
  "$preview": {
    "width": "1100px",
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
    "tsType": "'a'|'b'|'c'"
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
static fresh() { return { step: 0, sk: 0, open: 'gemini', done: {}, c: 0, cDeny: false, cDeny2: false, key: '', keySt: 'idle', folders: [['~/Downloads', 1, 'rw'], ['~/Documents', 1, 'rw'], ['~/Desktop', 1, 'rw'], ['~/Code', 0, 'rw'], ['~/Pictures', 0, 'r']].map(([p, on, a]) => ({ p, on: !!on, a })), perms: { acc: 'no', scr: 'no', notif: 'no' }, tried: false }; }
state = Component.fresh();
```

## Methods

`fresh` · `componentDidMount` · `componentWillUnmount` · `componentDidUpdate` · `later` · `ic` · `grant` · `scrollEnd` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`brain` · `key` · `folder` · `pointer` · `screen` · `bell` · `check` · `ok` · `warn` · `shield` · `fp` · `list` · `undo` · `hand` · `chevR` · `up` · `ext` · `dot` · `spark`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    brain: [['path', { d: 'M12 5a3 3 0 1 0-6 .1 4 4 0 0 0-2.5 5.8 4 4 0 0 0 .6 6.6A4 4 0 1 0 12 18Z' }], ['path', { d: 'M12 5a3 3 0 1 1 6 .1 4 4 0 0 1 2.5 5.8 4 4 0 0 1-.6 6.6A4 4 0 1 1 12 18Z' }], ['path', { d: 'M12 5v13' }]],
    key: [['circle', { cx: 8, cy: 15, r: 4 }], ['path', { d: 'm10.8 12.2 9.2-9.2M17 6l3 3M14 9l2 2' }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z' }]],
    pointer: [['path', { d: 'M4 4l7 17 2.5-7.5L21 11Z' }]],
    screen: [['rect', { x: 2.5, y: 4, width: 19, height: 13, rx: 2 }], ['path', { d: 'M8 21h8M12 17v4' }]],
    bell: [['path', { d: 'M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9M10.3 21a1.9 1.9 0 0 0 3.4 0' }]],
    check: [['path', { d: 'M5 12l5 5L20 7' }]],
    ok: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'm8.5 12 2.5 2.5 5-5' }]],
    warn: [['path', { d: 'M10.3 4.2 2.6 18a2 2 0 0 0 1.7 3h15.4a2 2 0 0 0 1.7-3L13.7 4.2a2 2 0 0 0-3.4 0Z' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    shield: [['path', { d: 'M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.7 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z' }]],
    fp: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1-.1 2.5-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21c.12-.6.43-2.3.5-3M2 12a10 10 0 0 1 18-6M21.8 16c.2-2 .13-5.35 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11M4 6h.01M4 12h.01M4 18h.01' }]],
    undo: [['path', { d: 'M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8' }], ['path', { d: 'M3 3v5h5' }]],
    hand: [['path', { d: 'M18 11V6a2 2 0 0 0-4 0v5M14 10V4a2 2 0 0 0-4 0v6M10 10.5V6a2 2 0 0 0-4 0v8' }], ['path', { d: 'M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.9-6-2.4l-3.6-3.6a2 2 0 0 1 2.8-2.8L7 15' }]],
    chevR: [['path', { d: 'm9 18 6-6-6-6' }]], chevD: [['path', { d: 'm6 9 6 6 6-6' }]],
    up: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    ext: [['path', { d: 'M7 17 17 7M7 7h10v10' }]],
    dot: [['circle', { cx: 12, cy: 12, r: 3.5, fill: 'currentColor' }]],
    spark: [['path', { d: 'M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8Z' }]],
  };
  static fresh() { return { step: 0, sk: 0, open: 'gemini', done: {}, c: 0, cDeny: false, cDeny2: false, key: '', keySt: 'idle', folders: [['~/Downloads', 1, 'rw'], ['~/Documents', 1, 'rw'], ['~/Desktop', 1, 'rw'], ['~/Code', 0, 'rw'], ['~/Pictures', 0, 'r']].map(([p, on, a]) => ({ p, on: !!on, a })), perms: { acc: 'no', scr: 'no', notif: 'no' }, tried: false }; }
  state = Component.fresh();
  componentDidMount() { this.kd = e => { if (e.altKey && e.code === 'Space') { e.preventDefault(); this.setState({ tried: true }); } }; window.addEventListener('keydown', this.kd); }
  componentWillUnmount() { window.removeEventListener('keydown', this.kd); (this.ts || []).forEach(clearTimeout); }
  componentDidUpdate(p) { if (p.demoKey !== this.props.demoKey || p.variant !== this.props.variant) { (this.ts || []).forEach(clearTimeout); this.setState(Component.fresh()); } }
  later(fn, ms) { (this.ts = this.ts || []).push(setTimeout(fn, this.props.reduceMotion ? Math.min(ms, 300) : ms)); }
  ic(n, sz, sw) { const h = React.createElement; return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] }))); }
  grant(id) { if (this.state.perms[id] !== 'no') return; this.setState(s => ({ perms: { ...s.perms, [id]: 'opening' } })); this.later(() => this.setState(s => ({ perms: { ...s.perms, [id]: 'yes' } })), 1400); }
  scrollEnd() { this.later(() => { if (this.sc) this.sc.scrollTo({ top: this.sc.scrollHeight, behavior: this.props.reduceMotion ? 'auto' : 'smooth' }); }, 60); }

  renderVals() {
    const S = this.state, P = this.props, vr = P.variant || 'a', rm = !!P.reduceMotion, h = React.createElement;
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2), tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const spin = h('span', { style: { width: 12, height: 12, borderRadius: '50%', border: '2px solid color-mix(in srgb, var(--primary-blue) 25%, transparent)', borderTopColor: 'var(--primary-blue)', animation: rm ? 'none' : 'obSpin .8s linear infinite', flex: 'none', display: 'block' } });
    const keyOk = S.keySt === 'ok';
    const K = { isKey: false, isFolder: false, isPerm: false, isInfo: false, isRisk: false, isHotkey: false };

    const keyRow = { ...K, isKey: true, icon: ic('key', 13), value: S.key, bd: S.keySt === 'bad' ? 'var(--danger)' : keyOk ? 'var(--success)' : 'var(--glass-stroke)',
      onChange: e => this.setState({ key: e.target.value, keySt: 'idle' }),
      onPaste: () => this.setState({ key: 'example-gemini-key-not-real-0000', keySt: 'idle' }),
      checkOp: S.key ? 1 : 0.45,
      check: () => { if (!S.key || S.keySt === 'busy') return; this.setState({ keySt: 'busy' }); this.later(() => this.setState(s => ({ keySt: s.key.trim().length >= 30 ? 'ok' : 'bad' })), 900); },
      hasStatus: S.keySt !== 'idle' || !S.key,
      statusFg: S.keySt === 'bad' ? ink('var(--danger)') : keyOk ? ink('var(--success)') : 'var(--fg-2)',
      statusIcon: S.keySt === 'busy' ? spin : S.keySt === 'bad' ? ic('warn', 12) : keyOk ? ic('ok', 12) : null,
      statusText: S.keySt === 'busy' ? 'Checking with Google…' : S.keySt === 'bad' ? 'That key wasn’t accepted. Check that it was copied in full.' : keyOk ? 'Key works. Saved to your login keychain.' : 'Get a free key at aistudio.google.com › Get API key.' };
    const folderRow = f => ({ ...K, isFolder: true, path: f.p, icon: ic('folder', 14), fg: f.on ? 'var(--fg-1)' : 'var(--fg-2)',
      sub: !f.on ? 'Not included. Tasks here will ask first.' : f.a === 'rw' ? 'Can read, move, rename and copy. Trash always asks.' : 'Can read and search, never change',
      boxBg: f.on ? 'var(--primary-blue)' : 'transparent', boxBd: f.on ? 'none' : '1.5px solid var(--fg-3)', checkIcon: f.on ? ic('check', 10, 3.2) : null,
      toggle: () => this.setState(s => ({ folders: s.folders.map(x => x.p === f.p ? { ...x, on: !x.on } : x) })), segOp: f.on ? 1 : 0.4,
      seg: [['r', 'Read Only'], ['rw', 'Read and Change']].map(([k, label]) => ({ label, bg: f.a === k ? 'var(--input-bg)' : 'transparent', sh: f.a === k ? '0 1px 2px rgba(0,0,0,.14)' : 'none', fg: f.a === k ? 'var(--fg-1)' : 'var(--fg-2)', on: () => this.setState(s => ({ folders: s.folders.map(x => x.p === f.p ? { ...x, a: k, on: true } : x) })) })) });
    const PM = { acc: ['Accessibility', 'pointer', 'var(--status-tool-call)', 'Lets Computer Use click and type in other apps. Any key or mouse move from you pauses it.'], scr: ['Screen Recording', 'screen', 'var(--primary-blue)', 'Lets it see the window it’s operating. Only during Computer Use, never stored.'], notif: ['Notifications', 'bell', 'var(--danger)', 'Shows task receipts and approval requests while the panel is hidden.'] };
    const permRow = id => { const st = S.perms[id], [name, icon, tile, why] = PM[id];
      return { ...K, isPerm: true, name, icon: ic(icon, 14, 2.2), tile, why, hasBtn: st === 'no', btn: () => this.grant(id), btnLabel: 'Open System Settings', btnIcon: ic('ext', 11),
        hasChip: st !== 'no', chip: st === 'yes' ? 'Granted' : 'Waiting…', chipIcon: st === 'yes' ? ic('check', 11, 3) : spin, chipBg: st === 'yes' ? tint('var(--success)', 14) : tint('var(--primary-blue)', 10), chipFg: st === 'yes' ? ink('var(--success)') : ink('var(--primary-blue)') }; };
    const info = (icon, tone, title, text) => ({ ...K, isInfo: true, icon: ic(icon, 14), iconFg: tone, tint: tint(tone, 14), title, text });
    const risk = (tone, label, icon, text) => ({ ...K, isRisk: true, tone, ink: ink(tone), band: tint(tone, 8), bd: tint(tone, 22), label, icon: ic(icon, 14), text });
    const hotRow = { ...K, isHotkey: true, bd: S.tried ? 'var(--success)' : 'var(--glass-stroke)', fg: S.tried ? ink('var(--success)') : 'var(--fg-2)', stIcon: S.tried ? ic('ok', 13) : null, text: S.tried ? 'That works. The panel opens wherever you are.' : 'Press ⌥ Space now to try it', change: () => {} };

    const welcomeRows = [info('list', 'var(--primary-blue)', 'Shows each step as it works', 'You see the plan, every command and every file it touches, and can correct it mid-task.'), info('shield', 'var(--warning)', 'Asks before anything risky', 'Moving files, running commands and using other apps wait for you. High-risk steps need Touch ID.'), info('undo', 'var(--success)', 'Every task ends with a receipt', 'Undo any change, any time, while the file is still where the task left it.')];
    const riskRows = [risk('var(--primary-blue)', 'LOW', 'shield', 'Reading files, running ls or git status. Asks once; Always Allow is fine.'), risk('var(--warning)', 'MEDIUM', 'warn', 'Moving or renaming files, installing packages, using another app.'), risk('var(--danger)', 'HIGH', 'fp', 'Trash, sudo, payments, System Settings. Always asks, with Touch ID.')];
    const asksBody = 'Before anything that changes your Mac, a card shows exactly what will run and what it can’t undo. Nothing runs until you choose. Esc denies; Return does nothing, so you can’t approve by accident.';
    const nF = S.folders.filter(f => f.on).length, nP = Object.values(S.perms).filter(v => v === 'yes').length;

    const STEPS = [
      { id: 'welcome', nav: 'Welcome', kicker: 'WELCOME', title: 'Good afternoon', body: 'AI Agent does things with the files and apps on this Mac when you ask in plain words. Setup takes about two minutes.', rows: welcomeRows },
      { id: 'gemini', nav: 'Connect Gemini', kicker: 'STEP 1 OF 5', title: 'Connect Gemini', body: 'AI Agent uses Google Gemini to understand requests and plan the steps. Files are only sent when a task reads them.', rows: [keyRow] },
      { id: 'folders', nav: 'Folders', kicker: 'STEP 2 OF 5', title: 'Choose the folders it can use', body: 'It reads and changes files only inside these. Anything else asks first. ~/Library, ~/.ssh and keychains are always off limits.', rows: S.folders.map(folderRow) },
      { id: 'mac', nav: 'Mac Permissions', kicker: 'STEP 3 OF 5 · OPTIONAL', title: 'Mac permissions', body: 'Only needed for Computer Use and notifications. Skip them and it asks the first time a task needs one.', rows: ['acc', 'scr', 'notif'].map(permRow) },
      { id: 'asks', nav: 'How It Asks', kicker: 'STEP 4 OF 5', title: 'How it asks', body: asksBody, rows: riskRows },
      { id: 'shortcut', nav: 'Shortcut', kicker: 'STEP 5 OF 5', title: 'Open it from anywhere', body: 'The panel floats over every app and snaps to the edge of the screen you drag it to.', rows: [hotRow] },
      { id: 'done', nav: 'Ready', kicker: 'READY', title: 'You’re set up', body: `Gemini is connected, ${nF} folder${nF === 1 ? '' : 's'} ${nF === 1 ? 'is' : 'are'} allowed and ${nP} of 3 Mac permissions are granted. Try one of these, or ask in your own words.`, rows: [], hasSugg: true },
    ];
    const sugg = ['Tidy my Downloads folder', 'Summarize PHYS210-Syllabus.pdf', 'Find screenshots older than a month'];

    const out = { isA: vr === 'a', isB: vr === 'b', isC: vr === 'c', isPanelV: vr !== 'a', inAnim: rm ? 'obFade 150ms ease-out' : 'obIn 250ms cubic-bezier(.2,.8,.2,1)', scRef: el => { this.sc = el; },
      i: { brain: ic('brain', 17), brainS: ic('brain', 15), brainL: ic('brain', 26, 1.8), ok: ic('ok', 14), up: ic('up', 13) }, sugg };

    if (vr === 'a') {
      const st = S.step, cur = STEPS[st], gate = cur.id === 'gemini' && !keyOk;
      const maxOk = keyOk ? STEPS.length - 1 : 1;
      out.rail = STEPS.map((s, k) => { const on = k === st, past = k < st, can = k <= maxOk;
        return { label: s.nav, bg: on ? 'var(--hover-bg)' : 'transparent', fg: can ? 'var(--fg-1)' : 'var(--fg-3)', cur: can ? 'pointer' : 'default', font: `${on ? 600 : 500} 12.5px/1 var(--font-system)`,
          mark: past ? ic('check', 10, 3.2) : String(k + 1), dotBg: past ? 'var(--success)' : on ? 'var(--primary-blue)' : 'transparent', dotFg: past || on ? '#fff' : 'var(--fg-2)', dotBd: past || on ? 'none' : '1px solid var(--fg-3)',
          on: () => can && this.setState(p => ({ step: k, sk: p.sk + 1 })) }; });
      out.cur = { ...cur, hasSugg: !!cur.hasSugg };
      out.stepAnim = rm ? 'obFade 150ms ease-out' : `obIn ${250 + (S.sk % 2)}ms cubic-bezier(.2,.8,.2,1)`;
      out.back = () => st > 0 && this.setState(p => ({ step: p.step - 1, sk: p.sk + 1 })); out.backOp = st > 0 ? 1 : 0.4;
      out.nextLabel = cur.id === 'done' ? 'Open AI Agent' : cur.id === 'welcome' ? 'Get Started' : cur.id === 'mac' && nP === 0 ? 'Skip for Now' : 'Continue';
      out.nextOp = gate ? 0.4 : 1; out.nextCur = gate ? 'not-allowed' : 'pointer'; out.nextTip = gate ? 'Check your key first' : '';
      out.next = () => { if (gate) return; if (cur.id === 'done') return this.setState(Component.fresh()); this.setState(p => ({ step: p.step + 1, sk: p.sk + 1 })); };
      return out;
    }

    if (vr === 'b') {
      const IT = STEPS.slice(1, 6);
      const isDone = id => id === 'gemini' ? keyOk : !!S.done[id];
      const status = { gemini: keyOk ? 'Connected' : 'Needed to start', folders: isDone('folders') ? `${nF} folder${nF === 1 ? '' : 's'}` : `${nF} suggested`, mac: nP ? `${nP} of 3 granted` : 'Optional, for Computer Use', asks: isDone('asks') ? 'Read' : 'About 30 seconds', shortcut: S.tried ? '⌥ Space works' : '⌥ Space' };
      if (S.tried && !S.done.shortcut) this.later(() => this.setState(s => ({ done: { ...s.done, shortcut: true } })), 0);
      out.bItems = IT.map((s, k) => { const d = isDone(s.id), open = S.open === s.id, req = s.id === 'gemini';
        return { title: s.title.replace('Choose the folders it can use', 'Choose folders'), body: s.body, rows: s.rows, open, bt: k ? '0.5px solid var(--glass-stroke)' : 'none', chev: ic(open ? 'chevD' : 'chevR', 12),
          status: status[s.id], stFg: d ? ink('var(--success)') : req ? ink('var(--primary-blue)') : 'var(--fg-2)',
          mark: d ? ic('check', 11, 3.2) : null, dotBg: d ? 'var(--success)' : 'transparent', dotFg: '#fff', dotBd: d ? 'none' : req ? '1.5px solid var(--primary-blue)' : '1.5px dashed var(--fg-3)',
          toggle: () => this.setState({ open: open ? null : s.id }),
          hasDone: !req && !(s.id === 'shortcut' && S.tried), doneLabel: d ? 'Close' : s.id === 'mac' ? (nP ? 'Done' : 'Skip for Now') : s.id === 'asks' ? 'Got It' : 'Done',
          done: () => { const nx = IT.slice(k + 1).find(x => !isDone(x.id)); this.setState(st => ({ done: { ...st.done, [s.id]: true }, open: nx ? nx.id : null })); } }; });
      if (keyOk && S.open === 'gemini' && !this._advanced) { this._advanced = true; this.later(() => this.setState({ open: 'folders' }), 700); }
      if (!keyOk) this._advanced = false;
      const nd = IT.filter(s => isDone(s.id)).length;
      out.bProg = IT.map(s => ({ bg: isDone(s.id) ? 'var(--success)' : 'color-mix(in srgb, var(--fg-1) 12%, transparent)' }));
      out.bAllDone = nd === 5; out.headRight = `Setup · ${nd} of 5`;
      out.comp = keyOk ? { ph: 'Ask me anything…', op: 1 } : { ph: 'Connect Gemini to start', op: 0.55 };
      return out;
    }

    const c = S.c, feed = [], user = text => feed.push({ isUser: true, text }), node = (icon, tone, text, sub, btnLabel, btn) => feed.push({ isNode: true, icon: ic(icon, 13), tone, text, hasSub: !!sub, sub: sub || '', hasBtn: !!btn, btn, btnLabel: btnLabel || '' });
    const card = o => feed.push({ isCard: true, icon: ic(o.icon || 'shield', 13), caps: o.caps, title: o.title, body: o.body, rows: o.rows || [], hasFoot: !!o.foot, foot: o.foot || '', btns: o.btns.map(b => ({ tip: '', cur: b.dis ? 'not-allowed' : 'pointer', op: b.dis ? 0.4 : 1, ...b, on: () => !b.dis && b.on() })) });
    const go = n => { this.setState({ c: n }); this.scrollEnd(); };
    const dl = S.folders[0];
    if (c === 0) {
      card({ icon: 'key', caps: 'ONE THING FIRST', title: 'Connect Gemini', body: 'AI Agent uses Google Gemini to understand what you ask. That’s the only setup. Folders and Mac permissions are asked for the first time a task needs them.', rows: [keyRow], btns: [{ label: 'Start Using AI Agent', dis: !keyOk, tip: keyOk ? '' : 'Check your key first', on: () => go(1) }] });
    } else {
      feed.push({ isGreet: true, text: 'Nothing else is set up yet. When a task needs a folder or permission, it asks right there.', chips: [['Tidy my Downloads folder', 'folder', 2], ['Submit my lab report on Canvas', 'pointer', 4]].map(([label, icon, n]) => ({ label, icon: ic(icon, 13), on: () => { this.setState({ cDeny: false, cDeny2: false }); go(n); } })) });
      if (c === 2 || c === 3) {
        user('Tidy my Downloads folder');
        node('ok', 'var(--success)', 'Understood: sort Downloads into folders');
        if (c === 2 && !S.cDeny) card({ icon: 'folder', caps: 'NEEDS A FOLDER', title: 'Allow access to ~/Downloads?', body: 'This task needs to read the files in Downloads and move them. AI Agent can’t see any of your folders yet.', rows: [{ ...folderRow({ ...dl, on: true }), toggle: () => {} }], foot: 'Moving files still shows you the plan first. Change folders anytime in Settings › Folders.', btns: [{ label: 'Not Now', on: () => this.setState({ cDeny: true }) }, { label: 'Allow Folder', on: () => go(3) }] });
        if (c === 2 && S.cDeny) node('hand', 'var(--status-idle)', 'Paused. It needs ~/Downloads to continue.', 'Nothing was read.', 'Allow Folder', () => { this.setState({ cDeny: false }); go(3); });
        if (c === 3) {
          node('ok', 'var(--success)', `Allowed ~/Downloads (${dl.a === 'rw' ? 'Read and Change' : 'Read Only'})`, 'Saved to Settings › Folders. It won’t ask again for this folder.');
          node('ok', 'var(--success)', 'Scanned 48 files');
          node('list', 'var(--primary-blue)', 'Plan ready: 48 changes into 5 folders', 'Nothing has moved yet.', 'Review Plan', () => {});
          node('spark', 'var(--fg-2)', 'Try Computer Use next', '', 'Submit Lab Report', () => go(4));
        }
      }
      if (c === 4 || c === 5) {
        user('Submit my lab report on Canvas');
        node('ok', 'var(--success)', 'Understood: upload Lab-report-final.pdf to PHYS 210 on Canvas in Safari');
        if (c === 4 && !S.cDeny2) { const both = S.perms.acc === 'yes' && S.perms.scr === 'yes';
          card({ icon: 'pointer', caps: 'NEEDS MAC PERMISSIONS', title: 'Computer Use needs 2 permissions', body: 'To use Safari for you, macOS has to let AI Agent see the window and control the pointer. You grant these once, in System Settings.', rows: ['acc', 'scr'].map(permRow), foot: 'You can take over at any time: moving the mouse or pressing a key pauses it.', btns: [{ label: 'Not Now', on: () => this.setState({ cDeny2: true }) }, { label: 'Continue', dis: !both, tip: both ? '' : 'Grant both first', on: () => go(5) }] }); }
        if (c === 4 && S.cDeny2) node('hand', 'var(--status-idle)', 'Paused. Computer Use needs Accessibility and Screen Recording.', 'You can upload it yourself, or grant them when ready.', 'Grant Now', () => this.setState({ cDeny2: false }));
        if (c === 5) {
          node('ok', 'var(--success)', 'Permissions granted', 'It won’t ask for these again. Turn them off in System Settings › Privacy & Security.');
          node('pointer', 'var(--status-tool-call)', 'Opening Safari at canvas.ubc.ca', 'Step 1 of 6 · Computer Use', 'Start Over', () => this.setState(Component.fresh()));
        }
      }
    }
    out.feed = feed.map(f => ({ isGreet: false, isUser: false, isNode: false, isCard: false, ...f }));
    out.headRight = c === 0 ? 'Not connected' : 'Plan';
    out.comp = c === 0 ? { ph: 'Connect Gemini to start', op: 0.55 } : { ph: 'Ask me anything…', op: 1 };
    return out;
  }
}
```
