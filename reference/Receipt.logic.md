# Task receipt (variant b) — logic and state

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
      "c",
      "d"
    ],
    "default": "a",
    "tsType": "'a'|'b'|'c'"
  },
  "outcome": {
    "editor": "enum",
    "options": [
      "ok",
      "partial",
      "failed",
      "stopped",
      "undone"
    ],
    "default": "ok",
    "tsType": "string"
  },
  "place": {
    "editor": "enum",
    "options": [
      "panel",
      "card",
      "window"
    ],
    "default": "panel",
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
static G = (() => {
static O = {
static fresh() { return { place: null, u: {}, allAt: false, confirm: false, busy: false, menu: false, exp: false, sec: {}, tab: 'changes', open: 3, more: {}, flash: '', tk: 0, view: 'kind', focus: null }; }
state = Component.fresh();
```

## Methods

`G` · `fresh` · `componentDidUpdate` · `componentWillUnmount` · `ic` · `st` · `say` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`ok` · `warn` · `fail` · `hand` · `undo` · `folder` · `pencil` · `trash` · `term` · `shield` · `note` · `share` · `copy` · `doc` · `chevR` · `chevD` · `ext` · `search` · `brain` · `play` · `retry` · `fp` · `x` · `win` · `minus` · `ring` · `up`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    ok: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'm8.5 12 2.5 2.5 5-5' }]],
    warn: [['path', { d: 'M10.3 4.2 2.6 18a2 2 0 0 0 1.7 3h15.4a2 2 0 0 0 1.7-3L13.7 4.2a2 2 0 0 0-3.4 0Z' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    fail: [['polygon', { points: '7.9 2 16.1 2 22 7.9 22 16.1 16.1 22 7.9 22 2 16.1 2 7.9' }], ['path', { d: 'm15 9-6 6M9 9l6 6' }]],
    hand: [['path', { d: 'M18 11V6a2 2 0 0 0-4 0v5M14 10V4a2 2 0 0 0-4 0v6M10 10.5V6a2 2 0 0 0-4 0v8' }], ['path', { d: 'M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.9-6-2.4l-3.6-3.6a2 2 0 0 1 2.8-2.8L7 15' }]],
    undo: [['path', { d: 'M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8' }], ['path', { d: 'M3 3v5h5' }]],
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.7-.9l-.8-1.2A2 2 0 0 0 7.9 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z' }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    trash: [['path', { d: 'M3 6h18M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2' }]],
    term: [['path', { d: 'm4 17 6-6-6-6M12 19h8' }]],
    shield: [['path', { d: 'M20 13c0 5-3.5 7.5-7.7 9a1 1 0 0 1-.7 0C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.2-2.7a1.2 1.2 0 0 1 1.6 0C14.5 3.8 17 5 19 5a1 1 0 0 1 1 1z' }]],
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    share: [['path', { d: 'M12 3v12M8 7l4-4 4 4M20 15v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-4' }]],
    copy: [['rect', { x: 8, y: 8, width: 13, height: 13, rx: 2 }], ['path', { d: 'M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2' }]],
    doc: [['path', { d: 'M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z' }], ['path', { d: 'M14 2v6h6M9 13h6M9 17h4' }]],
    chevR: [['path', { d: 'm9 18 6-6-6-6' }]],
    chevD: [['path', { d: 'm6 9 6 6 6-6' }]],
    ext: [['path', { d: 'M7 17 17 7M7 7h10v10' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7 }], ['path', { d: 'm20 20-3.5-3.5' }]],
    brain: [['path', { d: 'M12 5a3 3 0 1 0-6 .1 4 4 0 0 0-2.5 5.8 4 4 0 0 0 .6 6.6A4 4 0 1 0 12 18Z' }], ['path', { d: 'M12 5a3 3 0 1 1 6 .1 4 4 0 0 1 2.5 5.8 4 4 0 0 1-.6 6.6A4 4 0 1 1 12 18Z' }], ['path', { d: 'M12 5v13' }]],
    play: [['path', { d: 'M7 4l13 8-13 8Z' }]],
    retry: [['path', { d: 'M21 12a9 9 0 0 0-9-9 9.75 9.75 0 0 0-6.74 2.74L3 8M3 3v5h5M3 12a9 9 0 0 0 9 9 9.75 9.75 0 0 0 6.74-2.74L21 16M16 16h5v5' }]],
    fp: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1-.1 2.5-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21c.12-.6.43-2.3.5-3M2 12a10 10 0 0 1 18-6M21.8 16c.2-2 .13-5.35 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    win: [['rect', { x: 2.5, y: 4, width: 19, height: 16, rx: 2 }], ['path', { d: 'M2.5 9h19' }]],
    minus: [['circle', { cx: 12, cy: 12, r: 9 }], ['path', { d: 'M8 12h8' }]],
    ring: [['circle', { cx: 12, cy: 12, r: 8.5, strokeDasharray: '3 3' }]],
    up: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
  };
  static G = (() => {
    const p = n => String(n).padStart(2, '0');
    const mk = (id, label, path, verb, icon, names, subs) => ({ id, label, path, verb, icon, files: names.map((n, i) => ({ id: id + i, i, name: n, sub: subs ? subs[i] : '' })) });
    return [
      mk('inv', 'Invoices', '~/Documents/Invoices', 'moved', 'folder', Array.from({ length: 12 }, (_, i) => `Invoice-09${p(10 + i)}.pdf`)),
      mk('shots', 'Screenshots', '~/Pictures/Screenshots/2026-10', 'moved', 'folder', Array.from({ length: 17 }, (_, i) => `Screenshot 2026-10-${p(5 + i)} at ${p(9 + i % 8)}.${p((i * 7) % 60)}.02.png`)),
      mk('course', 'PHYS 210', '~/Documents/PHYS 210', 'moved', 'folder', ['PHYS210-Syllabus.pdf', 'Lab-1-Handout.pdf', 'Lab-report-draft.pdf', 'Problem-Set-3.pdf', 'Problem-Set-4.pdf', 'Midterm-Review.pdf', 'Lecture-07-Slides.pdf', 'Lecture-08-Slides.pdf']),
      mk('photos', 'Photo Imports', '~/Pictures/Imports', 'moved', 'folder', ['IMG_4402.HEIC', 'IMG_4403.HEIC', 'IMG_4417.HEIC', 'IMG_4420.HEIC']),
      mk('ren', 'Renamed in Place', '~/Downloads', 'renamed', 'pencil', ['Lease renewal 2026.pdf', '2026-10-19 Whiteboard.jpg', 'Packing list.txt', 'Flight confirmation SFO-JFK.pdf', 'Budget October.csv', 'Passport scan.pdf'], ['was document(3).pdf', 'was IMG_0021.jpg', 'was Untitled.txt', 'was download.pdf', 'was file_example.csv', 'was scan0001.pdf']),
      mk('trash', 'Moved to Trash', 'Recoverable until you empty the Trash', 'trashed', 'trash', ['Zoom-installer.dmg'], ['from ~/Downloads']),
    ];
  })();
  static O = {
    ok: { label: 'Succeeded', icon: 'ok', tone: 'var(--success)' },
    partial: { label: 'Partly Succeeded', icon: 'warn', tone: 'var(--warning)' },
    failed: { label: 'Failed', icon: 'fail', tone: 'var(--danger)' },
    stopped: { label: 'Stopped by You', icon: 'hand', tone: 'var(--status-idle)' },
    undone: { label: 'Undone', icon: 'undo', tone: 'var(--primary-blue)' },
  };
  static fresh() { return { place: null, u: {}, allAt: false, confirm: false, busy: false, menu: false, exp: false, sec: {}, tab: 'changes', open: 3, more: {}, flash: '', tk: 0, view: 'kind', focus: null }; }
  state = Component.fresh();
  componentDidUpdate(p) {
    const q = this.props;
    if (p.outcome !== q.outcome || p.place !== q.place || p.demoKey !== q.demoKey || p.variant !== q.variant) { clearTimeout(this.t); this.setState(Component.fresh()); }
  }
  componentWillUnmount() { clearTimeout(this.t); clearTimeout(this.ft); }
  ic(n, sz, sw) { const h = React.createElement; return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] }))); }
  st(o, gid, i) {
    if (o === 'failed' && gid !== 'inv') return 'notrun';
    if (o === 'stopped' && gid !== 'inv' && gid !== 'shots') return 'notrun';
    if (o === 'partial') { if (gid === 'shots' && (i === 3 || i === 4)) return 'skipped'; if (gid === 'inv' && i === 7) return 'locked'; if (gid === 'trash') return 'kept'; }
    if (gid === 'course' && i === 2) return 'cant';
    return 'done';
  }
  say(msg) { clearTimeout(this.ft); this.setState({ flash: msg, menu: false }); this.ft = setTimeout(() => this.setState({ flash: '' }), 2600); }

  renderVals() {
    const S = this.state, P = this.props, base = P.outcome || 'ok', vr = P.variant || 'a', place = S.place || P.place || 'panel', rm = !!P.reduceMotion;
    const h = React.createElement, ic = (n, z, w) => this.ic(n, z || 12, w || 2);
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const isWin = place === 'window', isPanel = place === 'panel', isCard = place === 'card';
    const bU = base === 'undone';
    const isU = f => bU || S.allAt || !!S.u[f.id];

    let done = 0, rev = 0, cant = 0, rem = 0;
    const gv = {};
    const groups = Component.G.map(g => {
      const fs = g.files.map(f => ({ ...f, s: this.st(base, g.id, f.i) })).filter(f => f.s !== 'notrun');
      let dn = 0, sk = 0, un = 0, grem = 0, kept = false;
      const rows = fs.map(f => {
        const undoable = f.s === 'done', undone = undoable && isU(f);
        if (f.s === 'done' || f.s === 'cant') dn++;
        if (f.s === 'skipped' || f.s === 'locked') sk++;
        if (f.s === 'kept') kept = true;
        if (f.s === 'cant') cant++;
        if (undone) un++; else if (undoable) grem++;
        const n = f.s === 'skipped' ? ['Skipped: open in Preview', 'warn']
          : f.s === 'locked' ? ['Skipped: file is locked', 'warn']
          : f.s === 'kept' ? ['Kept: you denied Move to Trash', 'warn']
          : f.s === 'cant' ? ["Can't undo: you moved it after this task", 'muted']
          : undone ? [g.id === 'trash' ? 'Put back in ~/Downloads' : g.id === 'ren' ? `Name restored (${f.sub.replace('was ', '')})` : 'Back in ~/Downloads', 'undo']
          : [f.sub, 'muted'];
        const nf = { warn: ink('var(--warning)'), muted: 'var(--fg-2)', undo: ink('var(--primary-blue)') }[n[1]];
        return {
          id: f.id, name: f.name, pri: f.s === 'done' && !undone ? 1 : 0,
          fg: undone ? 'var(--fg-2)' : 'var(--fg-1)',
          hasNote: !!n[0], note: n[0], noteFg: nf,
          noteIcon: n[1] === 'warn' ? ic('warn', 11) : n[1] === 'undo' ? ic('undo', 11) : null,
          hasBtn: undoable && !undone, btn: g.id === 'trash' ? 'Put Back' : 'Undo',
          undo: () => this.setState(s => ({ u: { ...s.u, [f.id]: true } })),
        };
      }).sort((a, b) => a.pri - b.pri);
      done += dn; rev += un; rem += grem;
      const all = !!S.more[g.id];
      const meta = (dn ? `${dn} ${g.verb}` : kept ? 'Kept in ~/Downloads' : '') + (sk ? ` · ${sk} skipped` : '') + (un ? ` · ${un} undone` : '');
      const v = {
        id: g.id, label: g.label, path: g.path, icon: ic(g.icon, 15), meta, show: fs.length > 0,
        canUndo: grem > 0 && fs.length > 1, undoLabel: `Undo ${grem}`,
        undo: () => this.setState(s => { const u = { ...s.u }; fs.forEach(f => { if (f.s === 'done') u[f.id] = true; }); return { u }; }),
        shown: all ? rows : rows.slice(0, 3), hasMore: rows.length > 3,
        moreLabel: all ? 'Show Fewer' : `Show All ${rows.length}`,
        toggleMore: () => this.setState(s => ({ more: { ...s.more, [g.id]: !s.more[g.id] } })),
      };
      gv[g.id] = v;
      return v;
    }).filter(g => g.show);

    const eff = (bU || S.allAt || (rem === 0 && rev > 0)) ? 'undone' : base;
    const OM = Component.O[eff], tone = OM.tone;
    const o = { label: OM.label, caps: OM.label.toUpperCase(), tone, ink: ink(tone), tint: tint(tone, 16), band: tint(tone, 9), icon: ic(OM.icon, isWin ? 18 : 15, 2.2) };
    const when = bU ? 'at 10:51' : 'just now';

    const T = { ok: '2m 14s', partial: '2m 31s', failed: '1m 02s', stopped: '1m 08s', undone: '2m 14s' }[base];
    const endT = { ok: '10:42', partial: '10:42', failed: '10:41', stopped: '10:41', undone: '10:42' }[base];
    const tok = { ok: ['18,420', '14,906', '3,514'], partial: ['19,880', '16,012', '3,868'], failed: ['9,240', '7,815', '1,425'], stopped: ['10,115', '8,530', '1,585'] }[bU ? 'ok' : base];
    const stepsRun = { ok: 6, undone: 6, partial: 6, failed: 4, stopped: 4 }[base];

    const TT = { ok: 'var(--success)', warn: 'var(--warning)', fail: 'var(--danger)', stop: 'var(--status-idle)', denied: 'var(--warning)', undo: 'var(--primary-blue)' };
    const cm = [
      { c: 'find ~/Downloads -maxdepth 1 -type f', m: 'exit 0 · 0.3s · 48 files', t: 'ok' },
      { c: 'mdls -name kMDItemContentType -name kMDItemWhereFroms ~/Downloads/*', m: 'exit 0 · 1.1s', t: 'ok' },
      { c: 'mv -n -- "$file" "$dest"   ×47, 5 destinations', m: { ok: 'exit 0 · 4.2s', undone: 'exit 0 · 4.2s', partial: 'exit 1 · 3 files failed · 4.6s', failed: 'exit 1 · Operation not permitted · 1.9s', stopped: 'Stopped by you · 2.4s' }[base], t: { partial: 'warn', failed: 'fail', stopped: 'stop' }[base] || 'ok' },
    ];
    if (base !== 'failed' && base !== 'stopped') cm.push({ c: `osascript -e 'tell app "Finder" to delete POSIX file "~/Downloads/Zoom-installer.dmg"'`, m: base === 'partial' ? 'Denied by you · not run' : 'exit 0 · 0.6s', t: base === 'partial' ? 'denied' : 'ok' });
    if (eff === 'undone') cm.push({ c: `mv -n -- "$dest/$file" ~/Downloads/   ×${rev}, undo`, m: `Undo · exit 0 · ${bU ? '3.8s · 10:51' : '3.6s · just now'}`, t: 'undo' });
    const cmds = cm.map((c, k) => ({ ...c, tone: TT[c.t], ink: c.t === 'ok' ? 'var(--fg-2)' : ink(TT[c.t]), bt: k ? '0.5px solid var(--depth-surface-stroke)' : 'none' }));

    const ap = [{ what: 'Plan: 48 changes, includes Trash', risk: 'HIGH', res: 'Approved with Touch ID', time: '10:41', t: 'ok' }];
    if (base !== 'failed' && base !== 'stopped') ap.push({ what: 'Move to Trash: Zoom-installer.dmg', risk: 'HIGH', res: base === 'partial' ? 'Denied' : 'Allowed with Touch ID', time: '10:42', t: base === 'partial' ? 'denied' : 'ok' });
    const apprs = ap.map((a, k) => ({ ...a, riskBg: tint('var(--danger)', 14), riskInk: ink('var(--danger)'), ink: a.t === 'ok' ? ink('var(--success)') : ink('var(--warning)'), icon: a.t === 'ok' ? ic('fp', 12) : ic('minus', 12), bt: k ? '0.5px solid var(--depth-surface-stroke)' : 'none' }));

    const created = (base === 'ok' || base === 'partial' || bU) ? [{ name: 'Downloads sorting rules', where: 'Notes › Personal', note: eff === 'undone' ? 'Kept when you undid the task' : 'Checklist · 6 rules' }] : [];

    const pr = [];
    if (base === 'partial') pr.push({ t: 'warn', s: 4, title: '3 files skipped', text: '2 screenshots are open in Preview and Invoice-0917.pdf is locked. Close or unlock them, then retry.' }, { t: 'warn', s: 5, title: 'Zoom-installer.dmg kept', text: 'You denied Move to Trash, so it stayed in Downloads.' });
    if (base === 'failed') pr.push({ t: 'fail', s: 4, title: 'Lost access to ~/Pictures', text: 'Full Disk Access for AI Agent was turned off during step 4. 12 invoices were moved before it stopped; the other 36 files weren’t touched.' });
    if (base === 'stopped') pr.push({ t: 'stop', s: 4, title: 'You stopped at step 4 of 6', text: '29 files were moved before you stopped. The other 19 weren’t touched, and no file is half-moved.' });
    if (eff === 'undone' && cant) pr.push({ t: 'undo', s: 4, title: `${cant} change can’t be undone`, text: 'You moved Lab-report-draft.pdf after this task, so it stays where you put it.' });
    const PI = { warn: 'warn', fail: 'fail', stop: 'hand', undo: 'undo' };
    const probV = pr.map(p => ({ ...p, tone: TT[p.t], bg: tint(TT[p.t], 10), icon: ic(PI[p.t], 14) }));

    const sentence = eff === 'undone' ? `You undid this task ${when}. ${rev} of ${done} changes are reversed${cant ? `; ${cant} file had moved since` : ''}. The note stays.`
      : { ok: 'Moved 41 files into 4 folders, renamed 6 and moved 1 installer to the Trash. Saved the sorting rules as a note.', partial: 'Moved 38 files into 4 folders and renamed 6. Skipped 3 files and kept 1 installer.', failed: 'Moved 12 invoices, then lost access to ~/Pictures at step 4. The other 36 files weren’t touched.', stopped: 'You stopped at step 4. Moved 29 files; the other 19 weren’t touched.' }[base];

    const SS0 = { ok: ['ok', 'ok', 'ok', 'ok', 'ok', 'ok'], undone: ['ok', 'ok', 'ok', 'ok', 'ok', 'ok'], partial: ['ok', 'ok', 'ok', 'warn', 'denied', 'ok'], failed: ['ok', 'ok', 'ok', 'fail', 'notrun', 'notrun'], stopped: ['ok', 'ok', 'ok', 'stop', 'notrun', 'notrun'] }[base];
    const SS = SS0.map((s, k) => (eff === 'undone' && (k === 3 || (k === 4 && s === 'ok'))) ? 'undo' : s);
    const SI = { ok: 'ok', warn: 'warn', fail: 'fail', stop: 'hand', denied: 'minus', notrun: 'ring', undo: 'undo' };
    const isD = vr === 'd';
    const strip = SS.map((s, k) => ({ bg: s === 'notrun' ? 'color-mix(in srgb, var(--fg-1) 12%, transparent)' : TT[s], cur: isD ? 'pointer' : 'default', tip: isD ? `Step ${k + 1}` : '', ol: isD && S.view === 'step' && S.open === k ? '1.5px solid var(--primary-blue)' : 'none', on: isD ? () => this.setState({ view: 'step', open: k, exp: true, focus: null }) : undefined }));
    const stripLine = { ok: '6 of 6 steps', undone: '6 of 6 steps, changes undone', partial: '6 of 6 steps, 2 with problems', failed: 'Failed at step 4 of 6', stopped: 'Stopped at step 4 of 6' }[eff === 'undone' ? 'undone' : base];
    const m4 = eff === 'undone' ? `${rev} changes undone` : { ok: '47 changes · 4.2s', partial: '44 changes · 3 skipped · 4.6s', failed: 'Failed after 12 moves · 1.9s', stopped: 'Stopped after 29 moves · 2.4s' }[base];
    const m5 = { ok: 'Allowed with Touch ID · 0.6s', partial: 'Denied by you', failed: 'Not run', stopped: 'Not run' }[base];
    const ST = [
      { title: 'Scan Downloads', meta: '48 files · 0.3s', cmds: [cmds[0]] },
      { title: 'Read file types and sources', meta: '1.1s', cmds: [cmds[1]] },
      { title: 'Plan approved by you', meta: 'Touch ID · 10:41', apprs: [apprs[0]] },
      { title: 'Move and rename files', meta: m4, groups: ['inv', 'shots', 'course', 'photos', 'ren'], cmds: [cmds[2]].concat(eff === 'undone' ? [cmds[cmds.length - 1]] : []) },
      { title: 'Move installer to Trash', meta: SS[4] === 'undo' ? 'Put back in ~/Downloads' : m5, groups: ['trash'], cmds: cmds[3] && cmds[3].t !== 'undo' ? [cmds[3]] : [], apprs: apprs[1] ? [apprs[1]] : [] },
      { title: 'Save sorting rules as a note', meta: SS[5] === 'notrun' ? 'Not run' : 'Downloads sorting rules', created },
    ];
    const steps = ST.map((s, k) => {
      const n = k + 1, open = S.open === k, stt = SS[k], nr = stt === 'notrun';
      const g = nr ? [] : (s.groups || []).map(id => gv[id]).filter(Boolean);
      const cs = nr ? [] : (s.cmds || []), as = nr ? [] : (s.apprs || []), cr = nr ? [] : (s.created || []);
      const ps = probV.filter(p => p.s === n);
      return {
        n, title: s.title, meta: s.meta, tone: nr ? 'var(--fg-3)' : TT[stt], icon: ic(SI[stt], 15),
        fg: nr ? 'var(--fg-2)' : 'var(--fg-1)', metaFg: (stt === 'ok' || nr) ? 'var(--fg-2)' : ink(TT[stt]),
        chev: ic(open ? 'chevD' : 'chevR', 12), open, bt: k ? '0.5px solid var(--depth-surface-stroke)' : 'none',
        toggle: () => this.setState(st => ({ open: st.open === k ? -1 : k })),
        probs: ps, groups: g, cmds: cs, apprs: as, created: cr,
        empty: nr, emptyText: base === 'failed' ? 'Not run because step 4 failed.' : 'Not run because you stopped the task at step 4.',
      };
    });

    const usage = [
      { k: 'Model', v: 'Gemini 2.5 Pro' },
      { k: 'Tokens', v: `${tok[0]} (${tok[1]} in · ${tok[2]} out)` },
      { k: 'Time', v: `${T} · 10:40–${endT}` },
      { k: 'Steps', v: `${stepsRun} of 6` },
      { k: 'Mode', v: 'Plan, Deep Think off' },
      { k: 'Started', v: 'Today 10:40 from the panel' },
    ];
    const usageLine = `Gemini 2.5 Pro · ${tok[0]} tokens (${tok[1]} in · ${tok[2]} out) · ${T} · Plan mode`;

    const fo = isD && S.view === 'kind' ? S.focus : null;
    const stats = [
      eff === 'undone' ? { k: 'Undone', v: `${rev} of ${done}`, f: 'changes' } : { k: 'Changes', v: String(done), f: 'changes' },
      { k: 'Commands', v: String(cmds.length), f: 'commands' },
      { k: 'Approvals', v: String(apprs.length), f: 'approvals' },
      { k: 'Time', v: T, f: 'usage' },
    ].map(x => { const on = fo === x.f; return { ...x, bg: on ? 'color-mix(in srgb, var(--primary-blue) 12%, var(--input-bg))' : 'var(--input-bg)', bd: on ? 'color-mix(in srgb, var(--primary-blue) 55%, transparent)' : 'var(--depth-surface-stroke)', kfg: on ? 'color-mix(in srgb, var(--primary-blue) 72%, var(--fg-1))' : 'var(--fg-2)', cur: isD ? 'pointer' : 'default', on: isD ? () => this.setState(s => ({ focus: s.view === 'kind' && s.focus === x.f ? null : x.f, view: 'kind', exp: true, sec: { ...s.sec, [x.f]: true } })) : undefined }; });
    const FL = { changes: 'Showing changes and created items', commands: 'Showing commands', approvals: 'Showing approvals', usage: 'Showing usage' };

    const sec = k => { const op = S.sec[k] !== false; return { disp: (!fo || fo === k || (fo === 'changes' && k === 'created')) ? 'flex' : 'none', open: op, chev: ic(op ? 'chevD' : 'chevR', 12), toggle: () => this.setState(s => ({ sec: { ...s.sec, [k]: !op } })) }; };
    const secs = { changes: { ...sec('changes'), count: eff === 'undone' ? `${rev} of ${done} undone` : String(done) }, commands: { ...sec('commands'), count: String(cmds.length) }, approvals: { ...sec('approvals'), count: String(apprs.length) }, created: { ...sec('created'), count: String(created.length) }, usage: sec('usage') };

    const TB = [['changes', 'Changes', done], ['commands', 'Commands', cmds.length], ['approvals', 'Approvals', apprs.length]].concat(created.length ? [['created', 'Created', created.length]] : []).concat([['usage', 'Usage', '']]);
    const tab = TB.some(t => t[0] === S.tab) ? S.tab : 'changes';
    const tabs = TB.map(([k, label, n]) => ({ label, n: String(n), bg: tab === k ? 'var(--input-bg)' : 'transparent', sh: tab === k ? '0 1px 2px rgba(0,0,0,.12)' : 'none', fg: tab === k ? 'var(--fg-1)' : 'var(--fg-2)', on: () => this.setState({ tab: k }) }));
    const tabIs = { changes: tab === 'changes', commands: tab === 'commands', approvals: tab === 'approvals', created: tab === 'created', usage: tab === 'usage' };

    const openConfirm = () => this.setState({ confirm: true, menu: false });
    const undoBtn = { label: 'Undo All', icon: ic('undo', 13), on: openConfirm, dis: rem === 0, op: rem === 0 ? 0.45 : 1 };
    const act = (label, icn, msg) => ({ label, icon: ic(icn, 13), on: () => this.say(msg), dis: false, op: 1 });
    const primary = eff === 'undone' ? act('Run Again', 'play', 'Started a new run in the panel. It will ask for approval again.')
      : { partial: act('Retry 3 Skipped', 'retry', 'Retrying the 3 skipped files in a new run.'), failed: act('Retry from Step 4', 'retry', 'Retrying from step 4. Turn Full Disk Access back on first.'), stopped: act('Resume from Step 4', 'play', 'Resuming from step 4 with the same approved plan.') }[base];
    const actions = eff === 'undone' ? [primary] : base === 'ok' ? [undoBtn] : [primary, undoBtn];
    const cardPrimary = base === 'ok' && eff !== 'undone' ? undoBtn : primary;

    const hasTrash = Component.G[5].files.some(f => this.st(base, 'trash', f.i) === 'done' && !isU(f));
    const confirmTitle = `Undo ${rem} change${rem === 1 ? '' : 's'}?`;
    const confirmSub = `Files go back to where they were before this task${hasTrash ? ', and Zoom-installer.dmg is put back from the Trash' : ''}.${cant ? ' Lab-report-draft.pdf stays where you moved it.' : ''} The note stays.`;
    const doUndo = () => { this.setState({ busy: true }); clearTimeout(this.t); this.t = setTimeout(() => this.setState({ busy: false, confirm: false, allAt: true }), rm ? 0 : 900); };
    const spinner = h('span', { style: { width: 13, height: 13, borderRadius: '50%', border: '2px solid color-mix(in srgb, var(--primary-blue) 25%, transparent)', borderTopColor: 'var(--primary-blue)', animation: rm ? 'none' : 'rcSpin .8s linear infinite', flex: 'none' } });

    const summaryText = `Tidy Downloads · ${OM.label}\n${sentence}\n${usageLine}`;
    const menuItems = [
      { label: 'Copy Summary', icon: ic('copy', 13), on: () => { try { navigator.clipboard && navigator.clipboard.writeText(summaryText).catch(() => {}); } catch (e) {} this.say('Summary copied.'); } },
      { label: 'Export as Markdown…', icon: ic('doc', 13), on: () => this.say('Saved “Tidy Downloads receipt.md” to ~/Documents.') },
      { label: 'Export as PDF…', icon: ic('doc', 13), on: () => this.say('Saved “Tidy Downloads receipt.pdf” to ~/Documents.') },
      { label: 'Share…', icon: ic('share', 13), on: () => this.say('Opened the macOS share sheet.') },
    ];

    const lastNode = eff === 'undone' ? { text: `You undid ${rev} changes`, t: bU ? '10:51' : 'now', tone: 'var(--primary-blue)' }
      : { ok: { text: 'Saved note: Downloads sorting rules', t: '10:42', tone: 'var(--success)' }, partial: { text: 'Saved note: Downloads sorting rules', t: '10:42', tone: 'var(--success)' }, failed: { text: 'Move and rename files: Operation not permitted', t: '10:41', tone: 'var(--danger)' }, stopped: { text: 'You stopped the task', t: '10:41', tone: 'var(--status-idle)' } }[base];

    const HI = { ok: 'ok', partial: 'warn', failed: 'fail', stopped: 'hand', undone: 'undo' };
    const hi = (title, meta, oc, cur) => ({ title, meta, icon: ic(HI[oc], 14), tone: Component.O[oc].tone, bg: cur ? 'var(--hover-bg)' : 'transparent' });
    const hist = [
      { g: 'Today', items: [hi('Tidy Downloads', `10:40 · ${OM.label}`, eff, true), hi('Summarize PHYS 210 syllabus', '09:12 · 1 note', 'ok'), hi('Rename lab photos by date', '08:30 · 24 changes', 'ok')] },
      { g: 'Yesterday', items: [hi('Find duplicate photos', '16:05 · 112 changes, 4 skipped', 'partial'), hi('Back up thesis drafts', '11:20 · Lost network drive', 'failed')] },
      { g: 'This Week', items: [hi('Clear Xcode caches', 'Tue · Stopped at step 2', 'stopped'), hi('Sort Desktop screenshots', 'Mon · 61 changes undone', 'undone')] },
    ];

    const cardLine = isD ? sentence : vr === 'a' ? `${done} changes · ${cmds.length} commands · ${T}` : vr === 'b' ? sentence : `${stripLine} · ${T}`;
    const hasProb = probV.length > 0 && eff !== 'undone';

    return {
      isA: vr === 'a', isB: vr === 'b', isC: vr === 'c', isD,
      showStats: vr === 'a' || isD, showSentence: vr === 'b' || isD, showStrip: vr === 'c' || isD,
      showKind: vr === 'a' || (isD && S.view === 'kind'), showSteps: vr === 'c' || (isD && S.view === 'step'),
      viewSeg: [['kind', 'By Kind'], ['step', 'By Step']].map(([k, label]) => ({ label, bg: S.view === k ? 'var(--input-bg)' : 'transparent', sh: S.view === k ? '0 1px 2px rgba(0,0,0,.12)' : 'none', fg: S.view === k ? 'var(--fg-1)' : 'var(--fg-2)', on: () => this.setState({ view: k }) })),
      hasFocus: !!fo, focusLabel: fo ? FL[fo] : '', clearFocus: () => this.setState({ focus: null }), isWin, isPanel, isCard, notCard: !isCard,
      i: { brain: ic('brain', 15), brainS: ic('brain', 12), xS: ic('x', 10, 2.4), win: ic('win', 13), undo: ic('undo', 13), undoS: ic('undo', 11), term: ic('term', 13), ext: ic('ext', 11), shieldS: ic('shield', 10, 2.4), note: ic('note', 15), share: ic('share', 13), okS: ic('ok', 13), search: ic('search', 13), up: ic('up', 13) },
      o, T, whenLine: eff === 'undone' && !bU ? `Undone just now · ${T}` : `${bU ? 'Undone 10:51' : endT} · ${T}`,
      sh: isWin ? { l: '20px', t: '10px', w: '1060px', h: '680px', r: '12px' } : { l: '670px', t: '20px', w: '400px', h: '660px', r: '20px' },
      colPad: isWin ? '22px 28px 0' : '12px 12px 14px',
      rc: isWin ? { bg: 'transparent', bd: 'none', sh: 'none', ov: 'visible', bandPad: '14px 16px', bandR: '12px', iconBox: '38px', tsz: '20px', inPad: '16px 0 0', sentSz: '15px' }
        : { bg: 'var(--card-bg)', bd: '0.5px solid var(--glass-stroke)', sh: 'var(--depth-surface-shadow)', ov: 'visible', bandPad: '10px 10px 10px 12px', bandR: '12px 12px 0 0', iconBox: '30px', tsz: '14px', inPad: '12px', sentSz: '13px' },
      act: isWin ? { pos: 'sticky', pad: '12px 0 16px', mar: '4px 0 0', bg: 'var(--panel-bg)', blur: 'blur(20px)' } : { pos: 'relative', pad: '12px 0 0', mar: '0', bg: 'transparent', blur: 'none' },
      stats, sentence, strip, stripLine, probs: probV, groups, cmds, apprs, created, hasCreated: created.length > 0, usage, usageLine, steps, secs, tabs, tabIs,
      showBody: isWin || S.exp, expLabel: S.exp ? 'Hide Details' : 'Show Details', expChev: ic(S.exp ? 'chevD' : 'chevR', 12, 2.4), toggleExp: () => this.setState(s => ({ exp: !s.exp })),
      openWin: () => this.setState({ place: 'window', confirm: false, menu: false }),
      actions, cardPrimary, menu: S.menu, menuItems, toggleMenu: () => this.setState(s => ({ menu: !s.menu })),
      confirm: S.confirm, confirmOff: !S.confirm, busy: S.busy, busyOff: !S.busy, confirmTitle, confirmSub, confirmBtn: `Undo ${rem}`, busyText: `Undoing ${rem} changes…`, spinner,
      cancelConfirm: () => this.setState({ confirm: false }), doUndo,
      flash: S.flash, hasFlash: !!S.flash,
      lastNode, hist, cardLine, cardCaption: hasProb ? 'Stays until you dismiss it, because something needs your attention. Also saved to Task History.' : 'Hides after 8 seconds unless you hover over it. Also saved to Task History.',
      inAnim: rm ? 'rcFade 150ms ease-out' : 'rcIn 250ms cubic-bezier(.2,.8,.2,1)', tabAnim: rm ? 'none' : 'rcFade 150ms ease-out',
      slideAnim: rm ? 'rcFade 200ms ease-out' : 'rcSlide 300ms cubic-bezier(.2,.8,.2,1)', fadeAnim: 'rcFade 200ms ease-out',
    };
  }
}
```
