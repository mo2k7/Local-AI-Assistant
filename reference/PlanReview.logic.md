# Plan review (variant b) — logic and state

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
static C = [
init() {
```

## Methods

`data` · `fmt` · `init` · `up` · `rootRef` · `listRef` · `editRef` · `componentDidMount` · `componentWillUnmount` · `componentDidUpdate` · `gOf` · `order` · `short` · `demo` · `pool` · `runInfo` · `startApply` · `moveTo` · `applyRev` · `openMenu` · `dOver` · `dDrop` · `commitEdit` · `ic` · `tree` · `flat` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`folder` · `file` · `music` · `arrowRight` · `pencil` · `copy` · `trash` · `check` · `checkCircle` · `minus` · `chevRight` · `chevDown` · `search` · `brain` · `finger` · `x` · `alert` · `move` · `list` · `tree` · `arrowUp` · `receipt` · `undo` · `stop` · `circle` · `dot`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    folder: [['path', { d: 'M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z' }]],
    file: [['path', { d: 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z' }], ['path', { d: 'M14 2v4a2 2 0 0 0 2 2h4' }]],
    music: [['path', { d: 'M9 18V5l12-2v13' }], ['circle', { cx: 6, cy: 18, r: 3 }], ['circle', { cx: 18, cy: 16, r: 3 }]],
    arrowRight: [['path', { d: 'M5 12h14M12 5l7 7-7 7' }]],
    pencil: [['path', { d: 'M17 3a2.8 2.8 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }]],
    copy: [['rect', { x: 8, y: 8, width: 14, height: 14, rx: 2 }], ['path', { d: 'M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2' }]],
    trash: [['path', { d: 'M3 6h18M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    checkCircle: [['circle', { cx: 12, cy: 12, r: 10 }], ['path', { d: 'm8.5 12 2.5 2.5 4.5-5' }]],
    minus: [['path', { d: 'M5 12h14' }]],
    chevRight: [['path', { d: 'm9 18 6-6-6-6' }]],
    chevDown: [['path', { d: 'm6 9 6 6 6-6' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7.5 }], ['path', { d: 'm20.5 20.5-4.2-4.2' }]],
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    finger: [['path', { d: 'M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4M14 13.12c0 2.38 0 6.38-1 8.88M17.29 21.02c.12-.6.43-2.3.5-3.02M2 12a10 10 0 0 1 18-6M2 16h.01M21.8 16c.2-2 .131-5.354 0-6M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2M8.65 22c.21-.66.45-1.32.57-2M9 6.8a6 6 0 0 1 9 5.2v2' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    alert: [['path', { d: 'm21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3' }], ['path', { d: 'M12 9v4M12 17h.01' }]],
    move: [['path', { d: 'M2 9V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H20a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-1' }], ['path', { d: 'M2 13h10M9 16l3-3-3-3' }]],
    list: [['path', { d: 'M9 6h11M9 12h11M9 18h11' }], ['circle', { cx: 4.5, cy: 6, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 12, r: 1, fill: 'currentColor' }], ['circle', { cx: 4.5, cy: 18, r: 1, fill: 'currentColor' }]],
    tree: [['path', { d: 'M21 12h-8M21 6H8M21 18h-8M3 6v4c0 1.1.9 2 2 2h3M3 10v6c0 1.1.9 2 2 2h3' }]],
    arrowUp: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    receipt: [['path', { d: 'M4 2v20l2-1 2 1 2-1 2 1 2-1 2 1 2-1 2 1V2l-2 1-2-1-2 1-2-1-2 1-2-1-2 1Z' }], ['path', { d: 'M8 8h8M8 12h8M8 16h5' }]],
    undo: [['path', { d: 'M9 14 4 9l5-5M4 9h10.5a5.5 5.5 0 0 1 0 11H11' }]],
    stop: [['rect', { x: 6, y: 6, width: 12, height: 12, rx: 2, fill: 'currentColor', stroke: 'none' }]],
    circle: [['circle', { cx: 12, cy: 12, r: 8 }]],
    dot: [['circle', { cx: 12, cy: 12, r: 5, fill: 'currentColor', stroke: 'none' }]],
  };
  static C = [
    { k: 'phys', code: 'PHYS 210', name: 'Thermal Physics', subs: ['Lectures', 'Assignments', 'Labs', 'Exams', 'Readings'], T: ['Temperature', 'Ideal Gases', 'First Law', 'Heat Engines', 'Entropy', 'Free Energy', 'Phase Changes', 'Kinetic Theory', 'Boltzmann Factor', 'Heat Capacity', 'Second Law', 'Carnot Cycle'] },
    { k: 'math', code: 'MATH 221', name: 'Linear Algebra', subs: ['Lectures', 'Assignments', 'Exams', 'Readings'], T: ['Vectors', 'Matrices', 'Row Reduction', 'Determinants', 'Eigenvalues', 'Orthogonality', 'Least Squares', 'Diagonalization', 'Vector Spaces', 'Linear Maps', 'Inner Products', 'SVD'] },
    { k: 'cpsc', code: 'CPSC 110', name: 'Computation and Programming', subs: ['Lectures', 'Problem Sets', 'Labs', 'Exams'], T: ['Data Definitions', 'Recursion', 'Lists', 'Trees', 'Abstraction', 'Accumulators', 'Graphs', 'Search', 'Mutual Recursion', 'Local Definitions', 'Generative Recursion', 'Testing'] },
    { k: 'engl', code: 'ENGL 112', name: 'University Writing', subs: ['Readings', 'Drafts', 'Feedback'], T: ['Rhetorical Situation', 'Genre', 'Summary', 'Synthesis', 'Argument', 'Citation', 'Revision', 'Peer Review', 'Research Proposal', 'Annotated Bibliography', 'Abstracts', 'Style'] },
    { k: 'econ', code: 'ECON 101', name: 'Microeconomics', subs: ['Lectures', 'Problem Sets', 'Readings', 'Exams'], T: ['Supply and Demand', 'Elasticity', 'Consumer Choice', 'Production', 'Costs', 'Perfect Competition', 'Monopoly', 'Oligopoly', 'Externalities', 'Public Goods', 'Labour Markets', 'Game Theory'] },
  ];
  static data() {
    let sd = 11; const R = () => (sd = (sd * 16807) % 2147483647) / 2147483647;
    const pad = n => String(n).padStart(2, '0'), low = t => t.toLowerCase(), snake = t => low(t).replace(/[^a-z0-9]+/g, '_');
    const DIRS = ['', '', '', '', '', 'old stuff', 'Untitled Folder', 'Canvas downloads', 'Fall 2026 maybe'];
    const days = ['Sep 4', 'Sep 9', 'Sep 16', 'Sep 23', 'Sep 30', 'Oct 7', 'Oct 14', 'Oct 21'];
    const items = []; let id = 0;
    const add = (o) => { const kb = o.kb !== undefined ? o.kb : Math.round(60 + R() * (o.big ? 24000 : 3200)); items.push({ id: 'i' + id++, on: true, edited: false, revised: false, trash: false, copy: false, beforeDir: DIRS[Math.floor(R() * DIRS.length)], mod: days[Math.floor(R() * days.length)], kind: 'PDF document', ...o, kb, origName: o.name }); };
    Component.C.forEach(c => {
      const num = c.code.split(' ')[1], kk = c.k, has = s => c.subs.includes(s), messy = () => R() < 0.27;
      if (has('Lectures')) {
        c.T.forEach((t, n0) => { const n = n0 + 1, clean = `Lecture ${pad(n)} – ${t}.pdf`, m = messy();
          add({ course: kk, sub: 'Lectures', beforeName: m ? [`${kk}${num}_lec${pad(n)}_${snake(t)}.pdf`, `L${n} ${low(t)} slides FINAL.pdf`, `lecture${n}.pdf`][n % 3] : clean, name: clean, big: true,
            why: m ? `The title slide reads “${c.code} · Lecture ${n} · ${t}”. Renamed to match the other lectures.` : `Name and title slide match ${c.code} lecture ${n}.` }); });
        [3, 6, 9].forEach(n => add({ course: kk, sub: 'Lectures', beforeName: `New Recording ${n * 3 + 11}.m4a`, name: `Lecture ${pad(n)} – Recording.m4a`, kind: 'Audio', big: true,
          why: `Recorded during the ${c.code} lecture slot. Matched to lecture ${n} by date and length.` }));
      }
      const asub = has('Assignments') ? 'Assignments' : has('Problem Sets') ? 'Problem Sets' : null;
      if (asub) {
        const label = asub === 'Assignments' ? 'Assignment' : 'Problem Set';
        for (let n = 1; n <= 8; n++) { const clean = `${label} ${pad(n)}.pdf`, m = messy();
          add({ course: kk, sub: asub, beforeName: m ? (n % 2 ? `hw${n}_${kk}_v2 final.pdf` : `${c.code.replace(' ', '')} HW${n} (submitted).pdf`) : clean, name: clean, why: m ? `The header reads “${c.code} · ${label} ${n}”.` : `Matches ${c.code} ${low(label)} ${n}.` }); }
        for (let n = 1; n <= 4; n++) { const clean = `${label} ${pad(n)} – Solutions.pdf`, m = messy();
          add({ course: kk, sub: asub, beforeName: m ? `${low(label).replace(' ', '')}${n}_sol.pdf` : clean, name: clean, why: `Posted solutions for ${c.code} ${low(label)} ${n}.` }); }
      }
      if (has('Labs')) for (let n = 1; n <= 6; n++) { const clean = `Lab ${pad(n)} – Report.docx`, m = messy();
        add({ course: kk, sub: 'Labs', beforeName: m ? `lab${n}report_draft3.docx` : clean, name: clean, kind: 'Word document', why: `Lab report ${n}. The first page names ${c.code}.` }); }
      if (has('Exams')) ['Midterm 1 – Practice.pdf', 'Midterm 1 – Solutions.pdf', 'Final – Practice 2025.pdf', 'Formula Sheet.pdf'].forEach((clean, i) => { const m = messy();
        add({ course: kk, sub: 'Exams', beforeName: m ? ['midterm1 practice (2).pdf', 'MT1_sol.pdf', 'final_2025_practice_exam.pdf', 'formulas.pdf'][i] : clean, name: clean, why: `Exam material for ${c.code}.` }); });
      if (has('Readings')) for (let n = 1; n <= (kk === 'engl' ? 12 : 6); n++) { const t = c.T[n - 1], clean = `Reading ${pad(n)} – ${t}.pdf`, m = messy();
        add({ course: kk, sub: 'Readings', beforeName: m ? `${snake(t)}_reading.pdf` : clean, name: clean, why: `Assigned reading on ${low(t)} from the ${c.code} syllabus.` }); }
      if (has('Drafts')) for (let e = 1; e <= 4; e++) for (let d = 1; d <= 2; d++) { const clean = `Essay ${e} – Draft ${d}.docx`, m = messy();
        add({ course: kk, sub: 'Drafts', beforeName: m ? `essay${e} draft${d} REAL.docx` : clean, name: clean, kind: 'Word document', why: `Draft ${d} of essay ${e} for ${c.code}.` }); }
      if (has('Feedback')) for (let n = 1; n <= 4; n++) { const clean = `Essay ${n} – Feedback.pdf`, m = messy();
        add({ course: kk, sub: 'Feedback', beforeName: m ? `feedback_essay${n}.pdf` : clean, name: clean, why: `Instructor feedback on essay ${n}.` }); }
    });
    const dupOf = items.filter(i => i.sub === 'Lectures' && i.name.endsWith('.pdf'));
    for (let k = 0; k < 10; k++) { const src = dupOf[(k * 7 + 3) % dupOf.length], nm = src.name.replace('.pdf', ' (1).pdf');
      add({ course: src.course, sub: 'Lectures', beforeName: nm, name: nm, trash: true, ts: 'duplicate', kb: src.kb, why: `Exact duplicate of ${src.name} (same SHA-256). The original is in the plan.` }); }
    [1, 2, 3].forEach(n => add({ course: 'engl', sub: 'Drafts', beforeName: `~$say ${n} draft.docx`, name: `~$say ${n} draft.docx`, trash: true, ts: 'Word lock file', kb: 1, kind: 'Word lock file', why: 'Lock file left behind when Word quit unexpectedly. Word recreates it when needed.' }));
    [['syllabus.pdf.crdownload', 'phys', 'Readings'], ['PS4_solutions.pdf.crdownload', 'cpsc', 'Problem Sets'], ['reading_week6.pdf.crdownload', 'econ', 'Readings']].forEach(([nm, c, s]) => add({ course: c, sub: s, beforeName: nm, name: nm, trash: true, ts: 'partial download', kb: 0, kind: 'Partial download', why: 'Unfinished Chrome download, 0 KB. The complete file is already in the plan.' }));
    ['Untitled.rtf', 'Untitled 2.rtf', 'Untitled 3.rtf'].forEach(nm => add({ course: 'engl', sub: 'Drafts', beforeName: nm, name: nm, trash: true, ts: 'empty', kb: 0, kind: 'Rich text', why: 'Empty document, 0 KB, never edited.' }));
    Component.C.forEach(c => add({ course: c.k, sub: '', beforeDir: '', beforeName: 'Academic Calendar 2026–27.pdf', name: 'Academic Calendar 2026–27.pdf', copy: true, kb: 830, why: 'Each course folder gets its own copy of the calendar. The original stays where it is.' }));
    return items;
  }
  static fmt(kb) { return kb < 1 ? 'Zero KB' : kb < 1024 ? kb + ' KB' : (kb / 1024).toFixed(1) + ' MB'; }

  init() {
    const items = Component.data(), groups = {};
    Component.C.forEach((c, i) => { groups[c.k] = { label: c.code + ' – ' + c.name, code: c.code, open: i === 0, edited: false, revised: false }; });
    groups.trash = { label: 'Trash', code: 'Trash', open: false };
    const first = items.find(i => i.course === 'phys' && !i.trash);
    return { items, groups, view: 'list', filter: 'all', q: '', sel: first.id, edit: null, editVal: '', menu: null, drag: null, over: null, rev: '', revFocus: false, revising: false, banner: null, snap: null,
      phase: 'review', p: 0, run: null, bGroup: 'phys', cur: 'phys', reviewed: {}, openA: { '': true, '/Fall 2026': true, '/Fall 2026/g:phys': true }, openB: { '': true } };
  }
  v = this.init();
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  listRef = (el) => { this.list = el; };
  editRef = (el) => { if (el && el !== this._ed) { this._ed = el; setTimeout(() => { el.focus(); el.select(); }, 0); } };

  componentDidMount() { this.dk = String(this.props.demoKey) + '|' + String(this.props.demo); if (this.props.demo && this.props.demo !== 'review') this.demo(this.props.demo); }
  componentWillUnmount() { clearInterval(this.iv); clearTimeout(this.rt); }
  componentDidUpdate() {
    const dk = String(this.props.demoKey) + '|' + String(this.props.demo);
    if (dk !== this.dk) { this.dk = dk; this.demo(this.props.demo || 'review'); }
    if (this.needScroll && this.list) { this.needScroll = false; const row = this.list.querySelector(`[data-id="${this.v.sel}"]`); if (row) { const L = this.list, top = row.offsetTop, b = top + row.offsetHeight; if (top < L.scrollTop + 40) L.scrollTop = Math.max(0, top - 44); else if (b > L.scrollTop + L.clientHeight) L.scrollTop = b - L.clientHeight + 6; } }
  }
  gOf(it) { return it.trash ? 'trash' : it.course; }
  order() { return [...Component.C.map(c => c.k), ...(this.v.groups.dups ? ['dups'] : []), 'trash']; }
  short(k) { const g = this.v.groups[k]; return k === 'trash' ? 'Trash' : g.revised || k === 'dups' ? g.label : g.code; }

  demo(n) {
    clearInterval(this.iv); clearTimeout(this.rt);
    this.v = this.init();
    const v = this.v, isC = this.props.variant === 'c';
    if (n === 'tree') v.view = 'tree';
    if (n === 'edits' || n === 'tree') {
      const ph = v.items.filter(i => i.course === 'phys' && !i.trash && !i.copy);
      const a = ph.find(i => i.sub === 'Lectures' && i.name !== i.beforeName) || ph[0];
      a.name = a.name.replace('.pdf', ' (annotated).pdf'); a.edited = true;
      ph.filter(i => i.sub === 'Readings').slice(0, 2).forEach(i => { i.course = 'math'; i.edited = true; });
      v.items.filter(i => i.course === 'econ' && i.sub === 'Readings').slice(0, 3).forEach(i => { i.on = false; });
      v.groups.math.open = true; v.sel = a.id;
      if (isC) { v.reviewed = { phys: 'approved', math: 'skipped' }; v.cur = 'cpsc'; }
    }
    if (n === 'revised') this.applyRev("Don't trash anything", true);
    if (['auth', 'applying', 'done'].includes(n) && isC) this.order().forEach(k => { v.reviewed[k] = 'approved'; });
    if (n === 'auth') { v.run = this.runInfo(); v.phase = 'auth'; }
    if (n === 'applying') { this.startApply(0.42); return; }
    if (n === 'done') { v.run = this.runInfo(); v.phase = 'done'; }
    this.forceUpdate();
  }
  pool() { const v = this.v; return this.props.variant === 'c' ? v.items.filter(it => v.reviewed[this.gOf(it)] === 'approved') : v.items; }
  runInfo() {
    const s = this.pool().filter(i => i.on), skip = s.find(i => !i.trash && !i.copy && i.sub === 'Lectures' && i.kind === 'PDF document');
    return { n: s.length, moved: s.filter(i => !i.trash && !i.copy).length, renamed: s.filter(i => !i.trash && i.name !== i.beforeName).length, copied: s.filter(i => i.copy).length, trashed: s.filter(i => i.trash).length, skip: skip ? skip.name : null, names: s.map(i => i.name), trash: s.some(i => i.trash) };
  }
  startApply(p0) {
    const v = this.v; v.run = this.runInfo(); v.phase = 'applying'; v.p = p0 || 0; this.forceUpdate();
    clearInterval(this.iv);
    this.iv = setInterval(() => { const p = this.v.p + 0.016; if (p >= 1) { clearInterval(this.iv); this.up({ p: 1, phase: 'done' }); } else this.up({ p }); }, 60);
  }
  moveTo(it, k, sub) {
    if (k === 'trash') { it.trash = true; it.copy = false; }
    else { it.trash = false; it.course = k; const c = Component.C.find(x => x.k === k); if (sub !== undefined) it.sub = sub; else if (k === 'dups') it.sub = ''; else if (c && !c.subs.includes(it.sub) && it.sub !== '') it.sub = c.subs[0]; }
    it.edited = true; it.on = true; if (this.v.groups[k]) this.v.groups[k].open = true;
  }
  applyRev(text, instant) {
    const v = this.v, done = () => {
      if (/trash|delet|duplicat|remove/i.test(text)) {
        const tr = v.items.filter(i => i.trash);
        if (!tr.length) { v.banner = { kind: 'muted', text: 'Nothing to change: no items go to Trash in this plan.' }; return; }
        v.snap = JSON.stringify({ items: v.items, groups: v.groups });
        v.groups.dups = { label: 'Duplicates and Leftovers', code: 'Duplicates', open: true, revised: true };
        tr.forEach(i => { i.trash = false; i.course = 'dups'; i.sub = ''; i.revised = true; });
        v.banner = { kind: 'rev', text: `Plan revised · ${tr.length} items now go to Fall 2026/Duplicates and Leftovers instead of Trash. Nothing is deleted, so Touch ID is no longer needed.` };
      } else if (/short|name|code|folder/i.test(text)) {
        v.snap = JSON.stringify({ items: v.items, groups: v.groups });
        Component.C.forEach(c => { v.groups[c.k].label = c.code; v.groups[c.k].revised = true; });
        v.banner = { kind: 'rev', text: 'Plan revised · course folders now use short names, like PHYS 210. 5 folders renamed. No files changed.' };
      } else v.banner = { kind: 'muted', text: 'The agent couldn’t map that to a change in this prototype. Try “Don’t trash anything” or “Use short folder names”.' };
    };
    if (instant) { done(); return; }
    this.up({ revising: true, rev: '' });
    this.rt = setTimeout(() => { done(); this.up({ revising: false }); }, 1400);
  }
  openMenu(e, id) {
    e.stopPropagation(); if (!this.root) return;
    const R = this.root.getBoundingClientRect(), sc = R.width / 1100, b = e.currentTarget.getBoundingClientRect();
    let x = (b.left - R.left) / sc, y = (b.bottom - R.top) / sc + 4;
    x = Math.min(x, 1100 - 282); if (y > 720 - 350) y = (b.top - R.top) / sc - 344;
    this.up({ menu: { id, x: Math.max(8, x) + 'px', y: Math.max(8, y) + 'px' }, sel: id });
  }
  dOver(e, k) { if (!this.v.drag) return; e.preventDefault(); e.dataTransfer.dropEffect = 'move'; if (this.v.over !== k) this.up({ over: k }); }
  dDrop(e, k) {
    e.preventDefault(); const id = this.v.drag || e.dataTransfer.getData('text/plain'), it = this.v.items.find(i => i.id === id);
    if (it && k && k !== 'all' && this.gOf(it) !== k) this.moveTo(it, k);
    this.up({ drag: null, over: null, sel: id || this.v.sel });
  }
  commitEdit = () => {
    const v = this.v, e = v.edit; if (!e) return; const val = v.editVal.trim();
    if (val) { if (e.id) { const it = v.items.find(i => i.id === e.id); if (it && it.name !== val) { it.name = val; it.edited = true; } } else if (e.g && v.groups[e.g].label !== val) { v.groups[e.g].label = val; v.groups[e.g].edited = true; } }
    this.up({ edit: null });
  };

  ic(n, sz, sw) {
    const h = React.createElement;
    return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] })));
  }
  tree(entries) {
    const root = { key: '', sk: '', name: 'School', dir: true, kids: new Map(), n: 0 };
    entries.forEach(e => { let nd = root; if (!e.emptyDir) root.n++;
      e.segs.forEach(([k, nm], i) => { const last = i === e.segs.length - 1, isDir = !last || !!e.emptyDir, key = nd.key + '/' + k;
        if (!nd.kids.has(key)) nd.kids.set(key, { key, sk: k, name: nm, dir: isDir, kids: new Map(), n: 0, e: isDir ? (e.emptyDir ? e : null) : e });
        nd = nd.kids.get(key); if (isDir && !e.emptyDir) nd.n++; }); });
    return root;
  }
  flat(root, open, auto) {
    const out = [{ nd: root, d: 0, open: true }];
    const rank = n => n.sk === '~trash' ? 2 : n.sk === 'Fall 2026' ? -1 : 0;
    const walk = (nd, d) => [...nd.kids.values()].sort((a, b) => rank(a) - rank(b) || (b.dir - a.dir) || a.name.localeCompare(b.name)).forEach(k => { const o = auto || !!open[k.key]; out.push({ nd: k, d, open: o }); if (k.dir && o) walk(k, d + 1); });
    walk(root, 1); return out;
  }

  renderVals() {
    const v = this.v, rm = !!this.props.reduceMotion, h = React.createElement;
    const variant = this.props.variant || 'a', isA = variant === 'a', isB = variant === 'b', isC = variant === 'c';
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2);
    const tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 72%, var(--fg-1))`;
    const G = v.groups, C = Component.C, fmt = Component.fmt, gOf = it => this.gOf(it), order = this.order();
    const s = { search: ic('search', 12, 2.2), pencil: ic('pencil', 12, 2), check: ic('check', 12, 2.4), minus: ic('minus', 12, 2.4), x: ic('x', 12, 2.4), arrowUp: ic('arrowUp', 12, 2.4) };
    const xs = { chevDown: ic('chevDown', 10, 2.4), pencil: ic('pencil', 10, 2.2), undo: ic('undo', 10, 2.4), x: ic('x', 10, 2.4), stop: ic('stop', 10, 2.4) };
    const op = it => it.trash ? 'trash' : it.copy ? 'copy' : it.name !== it.beforeName ? 'rename' : 'move';
    const OPS = { move: ['arrowRight', 'var(--fg-2)', 'Move'], rename: ['pencil', 'var(--primary-blue)', 'Move and rename'], copy: ['copy', 'var(--info)', 'Copy'], trash: ['trash', 'var(--danger)', 'Move to Trash'] };
    const fits = (it, f) => f === 'all' || (f === 'move' ? !it.trash && !it.copy : f === 'rename' ? !it.trash && it.name !== it.beforeName : f === 'copy' ? it.copy : it.trash);
    const q = v.q.trim().toLowerCase();
    const vis = v.items.filter(it => fits(it, v.filter) && (!q || it.name.toLowerCase().includes(q) || it.beforeName.toLowerCase().includes(q)));
    const scope = isC ? vis.filter(it => gOf(it) === v.cur) : isB && v.bGroup !== 'all' ? vis.filter(it => gOf(it) === v.bGroup) : vis;
    const subIdx = it => { const c = C.find(x => x.k === it.course); return c ? c.subs.indexOf(it.sub) : 0; };
    const sorter = (a, b) => subIdx(a) - subIdx(b) || a.name.localeCompare(b.name);
    const cb = st => st === 'off' ? { bg: 'var(--input-bg)', bd: 'color-mix(in srgb, var(--fg-1) 30%, transparent)', icon: null } : { bg: 'var(--primary-blue)', bd: 'var(--primary-blue)', icon: ic(st === 'on' ? 'check' : 'minus', 10, 3.2) };
    const tri = list => { const n = list.filter(i => i.on).length; return n === 0 ? 'off' : n === list.length ? 'on' : 'mixed'; };
    const stopE = e => e.stopPropagation();
    const editing = id => !!(v.edit && v.edit.id === id);
    const tagOf = it => it.revised ? ['Revised', 'var(--primary-blue)'] : it.edited ? ['Edited', 'var(--fg-2)'] : null;

    const itemRow = (it) => {
      const o = op(it), O = OPS[o], tg = tagOf(it), g = gOf(it), ed = editing(it.id);
      return { isGroup: false, isItem: true, id: it.id, cb: cb(it.on ? 'on' : 'off'), toggle: (e) => { e.stopPropagation(); it.on = !it.on; this.forceUpdate(); },
        beforeDir: it.beforeDir ? it.beforeDir + '/' : '', beforeName: it.beforeName, beforePath: '~/Documents/School/' + (it.beforeDir ? it.beforeDir + '/' : '') + it.beforeName,
        opIcon: ic(O[0], 12, 2.1), opTone: it.on ? O[1] : 'var(--fg-3)', opLabel: it.on ? O[2] : 'Not included',
        editing: ed, notEditing: !ed, hasDest: it.on && !it.trash, noDest: !(it.on && !it.trash),
        dest: (isB ? this.short(g) + ' / ' : '') + (it.sub || 'Folder root'),
        afterName: !it.on ? (it.copy ? 'Not copied' : 'Stays where it is') : it.trash ? 'Trash · ' + it.ts : it.name,
        afterFg: !it.on ? 'var(--fg-2)' : it.trash ? ink('var(--danger)') : 'var(--fg-1)',
        line2: o === 'rename' ? 'was ' + it.beforeName + (it.beforeDir ? ' · in ' + it.beforeDir : '') : o === 'trash' ? it.why : o === 'copy' ? 'copy · the original stays in School' : 'from ' + (it.beforeDir || 'School'),
        canEdit: it.on && !it.trash, startEdit: (e) => { if (e) e.stopPropagation(); if (!it.on || it.trash) return; this.up({ edit: { id: it.id }, editVal: it.name, sel: it.id }); },
        hasTag: !!tg, tag: tg ? tg[0] : '', tagBg: tg ? tint(tg[1], 13) : '', tagFg: tg ? ink(tg[1]) : '',
        size: fmt(it.kb), bg: v.sel === it.id ? tint('var(--primary-blue)', 12) : 'transparent', op: it.on ? 1 : 0.62,
        select: () => { if (v.sel !== it.id) this.up({ sel: it.id }); }, openMenu: (e) => this.openMenu(e, it.id),
        dragStart: (e) => { e.dataTransfer.setData('text/plain', it.id); e.dataTransfer.effectAllowed = 'move'; this.v.drag = it.id; },
        dragOver: (e) => this.dOver(e, g), drop: (e) => this.dDrop(e, g) };
    };

    const drows = [], crows = [], flatIds = [];
    if (isA || isC) {
      (isC ? [v.cur] : order).forEach(k => {
        if (!G[k]) return; const all = v.items.filter(it => gOf(it) === k), its = scope.filter(it => gOf(it) === k).sort(sorter);
        if (!its.length && !isC) return;
        if (isA) { const n = all.filter(i => i.on).length, ge = !!(v.edit && v.edit.g === k), tg = G[k].revised ? ['Revised', 'var(--primary-blue)'] : G[k].edited ? ['Renamed', 'var(--fg-2)'] : k === 'trash' ? null : ['New folder', 'var(--primary-blue)'];
          drows.push({ isGroup: true, isItem: false, cb: cb(tri(all)), toggle: () => { const on = all.some(i => !i.on); all.forEach(i => { i.on = on; }); this.forceUpdate(); },
            chev: ic(G[k].open ? 'chevDown' : 'chevRight', 10, 2.6), toggleOpen: () => { G[k].open = !G[k].open; this.forceUpdate(); },
            icon: ic(k === 'trash' ? 'trash' : 'folder', 13, 1.9), tone: k === 'trash' ? ink('var(--danger)') : 'var(--primary-blue)',
            path: k === 'trash' ? '' : 'Fall 2026 / ', label: G[k].label, editing: ge, notEditing: !ge, canEdit: k !== 'trash',
            startEdit: (e) => { e.stopPropagation(); this.up({ edit: { g: k }, editVal: G[k].label }); },
            hasTag: !!tg, tag: tg ? tg[0] : '', tagBg: tg ? tint(tg[1], 12) : '', tagFg: tg ? ink(tg[1]) : '',
            summary: `${its.length < all.length ? its.length + ' of ' : ''}${all.length} ${all.length === 1 ? 'change' : 'changes'} · ${n === all.length ? 'all included' : n + ' included'}`,
            ol: v.drag && v.over === k ? 'inset 0 0 0 2px ' + tint('var(--primary-blue)', 65) : 'none', dragOver: (e) => this.dOver(e, k), drop: (e) => this.dDrop(e, k) }); }
        if (isC || G[k].open) its.forEach(it => { drows.push(itemRow(it)); flatIds.push(it.id); });
      });
    }
    if (isB) scope.slice().sort((a, b) => order.indexOf(gOf(a)) - order.indexOf(gOf(b)) || sorter(a, b)).forEach(it => { crows.push(itemRow(it)); flatIds.push(it.id); });

    const scopeAll = isC ? v.items.filter(it => gOf(it) === v.cur) : isB && v.bGroup !== 'all' ? v.items.filter(it => gOf(it) === v.bGroup) : v.items;
    const allState = tri(scopeAll);
    const allToggle = () => { const on = scopeAll.some(i => !i.on); scopeAll.forEach(i => { i.on = on; }); this.forceUpdate(); };

    let trees = [];
    const showTrees = v.view === 'tree';
    if (showTrees) {
      const S = scope, bE = [], aE = [], seen = new Set(), srcSeen = new Set();
      S.forEach(it => { const key = it.beforeDir + '/' + it.beforeName; if (seen.has(key)) return; seen.add(key); bE.push({ segs: it.beforeDir ? [[it.beforeDir, it.beforeDir], [key, it.beforeName]] : [[key, it.beforeName]], it }); });
      S.forEach(it => {
        const src = it.beforeDir + '/' + it.beforeName, stay = () => { if (srcSeen.has(src)) return; srcSeen.add(src); aE.push({ segs: it.beforeDir ? [[it.beforeDir, it.beforeDir], [src, it.beforeName]] : [[src, it.beforeName]], it, stay: true }); };
        if (it.copy) stay();
        if (!it.on) { if (!it.copy) stay(); return; }
        if (it.trash) { aE.push({ segs: [['~trash', 'Trash'], ['t' + it.id, it.name]], it }); return; }
        const g = gOf(it); aE.push({ segs: [['Fall 2026', 'Fall 2026'], ['g:' + g, G[g].label], ...(it.sub ? [['s:' + it.sub, it.sub]] : []), [it.id, it.name]], it });
      });
      if (!isC && v.filter === 'all' && !q) [...new Set(v.items.map(i => i.beforeDir).filter(Boolean))].forEach(d => { if (!aE.some(e => e.segs[0][0] === d)) aE.push({ segs: [[d, d]], emptyDir: true }); });
      const copiesOf = {}; v.items.filter(i => i.copy && i.on).forEach(i => { copiesOf[i.beforeName] = (copiesOf[i.beforeName] || 0) + 1; });
      const mkRows = (root, side) => {
        const open = side === 'a' ? v.openA : v.openB;
        const fl = this.flat(root, open, isC), cap = (v.more && v.more[side]) ? 9999 : 90, extra = fl.length - cap;
        const out = fl.slice(0, cap).map(({ nd, d, open: o }) => {
          const e = nd.e, it = e && e.it, isSel = !!it && it.id === v.sel && !nd.dir;
          const r = { pad: (8 + d * 16) + 'px', chev: nd.dir && nd.key !== '' ? ic(o ? 'chevDown' : 'chevRight', 9, 2.6) : null, name: nd.name, w: nd.dir ? 600 : 400, fg: 'var(--fg-1)', deco: 'none', op: 1,
            bg: isSel ? tint('var(--primary-blue)', 13) : 'transparent', hasCb: false, cb: cb('off'), toggle: stopE, hasBadge: false, hasCount: false, count: '', icon: null, tone: 'var(--fg-2)' };
          if (nd.dir) {
            const isTrash = nd.sk === '~trash', isG = nd.sk.startsWith('g:'), gk = isG ? nd.sk.slice(2) : null, isNew = side === 'a' && (nd.sk === 'Fall 2026' || isG || nd.sk.startsWith('s:'));
            r.icon = ic(isTrash ? 'trash' : 'folder', 13, 1.9); r.tone = isTrash ? ink('var(--danger)') : 'var(--primary-blue)';
            if (nd.key === '') { r.name = 'School'; r.chev = null; }
            r.hasCount = !e; r.count = String(nd.n);
            if (isNew && (nd.sk === 'Fall 2026' || isG)) { r.hasBadge = true; r.badge = 'New'; r.bBg = tint('var(--primary-blue)', 12); r.bFg = ink('var(--primary-blue)'); }
            if (e && e.emptyDir) { r.hasBadge = true; r.badge = 'Empty · kept'; r.bBg = 'color-mix(in srgb, var(--fg-1) 6%, transparent)'; r.bFg = 'var(--fg-2)'; r.fg = 'var(--fg-2)'; }
            if (isG && G[gk]) { const all = v.items.filter(i => gOf(i) === gk); r.hasCb = true; r.cb = cb(tri(all)); r.toggle = (ev) => { ev.stopPropagation(); const on = all.some(i => !i.on); all.forEach(i => { i.on = on; }); this.forceUpdate(); }; }
            r.click = () => { if (nd.key === '') return; open[nd.key] = !o; this.forceUpdate(); };
          } else {
            const o2 = op(it); r.icon = ic(it.kind === 'Audio' ? 'music' : 'file', 12, 1.9); r.click = () => this.up({ sel: it.id });
            if (side === 'b') {
              if (!it.on) { r.hasBadge = true; r.badge = 'Stays'; r.bBg = 'color-mix(in srgb, var(--fg-1) 6%, transparent)'; r.bFg = 'var(--fg-2)'; }
              else if (o2 === 'trash') { r.deco = 'line-through'; r.fg = ink('var(--danger)'); r.hasBadge = true; r.badge = 'To Trash'; r.bBg = tint('var(--danger)', 12); r.bFg = ink('var(--danger)'); }
              else if (it.copy) { r.hasBadge = true; r.badge = `Copied ×${copiesOf[it.beforeName] || 0}`; r.bBg = tint('var(--info)', 12); r.bFg = ink('var(--info)'); }
              else { r.hasCount = true; r.count = '→ ' + this.short(gOf(it)); }
            } else {
              const tg = tagOf(it);
              if (e.stay) { r.fg = 'var(--fg-2)'; if (!it.copy) { r.hasCb = true; r.cb = cb('off'); r.toggle = (ev) => { ev.stopPropagation(); it.on = true; this.forceUpdate(); }; r.hasBadge = true; r.badge = 'Stays'; r.bBg = 'color-mix(in srgb, var(--fg-1) 6%, transparent)'; r.bFg = 'var(--fg-2)'; } }
              else { r.hasCb = true; r.cb = cb('on'); r.toggle = (ev) => { ev.stopPropagation(); it.on = false; this.forceUpdate(); };
                if (tg) { r.hasBadge = true; r.badge = tg[0]; r.bBg = tint(tg[1], 13); r.bFg = ink(tg[1]); }
                else if (o2 === 'rename') { r.hasBadge = true; r.badge = 'Renamed'; r.bBg = tint('var(--primary-blue)', 10); r.bFg = ink('var(--primary-blue)'); }
                else if (o2 === 'copy') { r.hasBadge = true; r.badge = 'Copy'; r.bBg = tint('var(--info)', 12); r.bFg = ink('var(--info)'); }
                if (o2 === 'trash') r.fg = ink('var(--danger)'); }
            }
          }
          return r;
        });
        if (extra > 0) out.push({ pad: '30px', chev: null, name: `Show ${extra} more`, w: 500, fg: ink('var(--primary-blue)'), deco: 'none', op: 1, bg: 'transparent', hasCb: false, cb: cb('off'), toggle: stopE, hasBadge: false, hasCount: false, count: '', icon: null, tone: 'var(--fg-2)', click: () => { v.more = { ...(v.more || {}), [side]: true }; this.forceUpdate(); } });
        return out;
      };
      const bRoot = this.tree(bE), aRoot = this.tree(aE);
      trees = [{ title: 'Before', sub: `~/Documents/School · ${bE.length} files`, br: '0.5px solid var(--glass-stroke)', rows: mkRows(bRoot, 'b') },
        { title: 'After', sub: isC ? G[v.cur].label : `${S.filter(i => i.on).length} of ${S.length} changes included`, br: 'none', rows: mkRows(aRoot, 'a') }];
    }

    const counts = { all: v.items.length, move: v.items.filter(i => fits(i, 'move')).length, rename: v.items.filter(i => fits(i, 'rename')).length, copy: v.items.filter(i => i.copy).length, trash: v.items.filter(i => i.trash).length };
    const chipDef = [['all', 'All', 'list', 'var(--fg-2)'], ['move', 'Moves', 'arrowRight', 'var(--fg-2)'], ['rename', 'Renames', 'pencil', 'var(--primary-blue)'], ['copy', 'Copies', 'copy', 'var(--info)'], ['trash', 'Trash', 'trash', 'var(--danger)']];
    const chips = chipDef.filter(([k]) => k === 'all' || counts[k] > 0).map(([k, label, icon, tone]) => { const on = v.filter === k; return { label, n: String(counts[k]), icon: ic(icon, 11, 2.2), tone: ink(tone), bg: on ? tint('var(--primary-blue)', 12) : 'transparent', bd: on ? tint('var(--primary-blue)', 40) : 'var(--glass-stroke)', on: () => this.up({ filter: k }) }; });

    const steps = ['Clarify', 'Discover', 'Propose', 'Approve', 'Apply'];
    const curStep = v.phase === 'applying' ? 4 : v.phase === 'done' || v.phase === 'stopped' ? 5 : 3;
    const stepsOut = steps.map((label, i) => ({ label, sep: i < steps.length - 1, icon: i < curStep ? ic('check', 10, 3) : null,
      bg: i === curStep ? tint('var(--primary-blue)', 13) : 'transparent', fg: i === curStep ? ink('var(--primary-blue)') : i < curStep ? 'var(--fg-2)' : 'var(--fg-3)' }));
    const views = [['list', 'List', 'list'], ['tree', 'Tree', 'tree']].map(([k, label, icon]) => { const on = v.view === k; return { label, icon: ic(icon, 12, 2.1), bg: on ? 'var(--input-bg)' : 'transparent', sh: on ? '0 1px 2px rgba(0,0,0,.1), 0 0 0 0.5px var(--glass-stroke)' : 'none', fg: on ? 'var(--fg-1)' : 'var(--fg-2)', on: () => this.up({ view: k }) }; });

    const groupsWith = order.filter(k => G[k] && v.items.some(i => gOf(i) === k));
    let side = [], sideTitle = '', sideNote = '', sideFoot = '';
    if (isB) {
      sideTitle = 'Destinations'; sideNote = ''; sideFoot = 'Drag changes onto a folder to send them there. Double-click a folder to rename it.';
      side = [{ k: 'all', label: 'All Changes', n: String(v.items.length), hasCb: false, icon: ic('list', 13, 2), tone: 'var(--fg-2)', hasSub: false }].concat(groupsWith.map(k => {
        const all = v.items.filter(i => gOf(i) === k), n = all.filter(i => i.on).length;
        return { k, label: G[k].label, hasSub: true, sub: k === 'trash' ? 'Needs Touch ID' : n === all.length ? 'All included' : `${n} of ${all.length} included`, n: String(all.length), hasCb: true, cb: cb(tri(all)), toggle: (e) => { e.stopPropagation(); const on = all.some(i => !i.on); all.forEach(i => { i.on = on; }); this.forceUpdate(); }, icon: ic(k === 'trash' ? 'trash' : 'folder', 13, 1.9), tone: k === 'trash' ? ink('var(--danger)') : 'var(--primary-blue)' };
      })).map(g => { const ge = !!(v.edit && v.edit.g === g.k); return { ...g, hasStatus: false, editing: ge, notEditing: !ge, bg: v.bGroup === g.k ? tint('var(--primary-blue)', 12) : 'transparent', ol: v.drag && v.over === g.k && g.k !== 'all' ? 'inset 0 0 0 2px ' + tint('var(--primary-blue)', 65) : 'none',
        pick: () => this.up({ bGroup: g.k }), startEdit: () => { if (g.k !== 'all' && g.k !== 'trash') this.up({ edit: { g: g.k }, editVal: G[g.k].label }); }, dragOver: (e) => this.dOver(e, g.k), drop: (e) => this.dDrop(e, g.k) }; });
    }
    if (isC) {
      const nRev = groupsWith.filter(k => v.reviewed[k]).length;
      sideTitle = 'Review by Folder'; sideNote = `${nRev} of ${groupsWith.length}`; sideFoot = 'Approve or skip each folder. Nothing changes on disk until you press Apply. Drag a change onto another folder to move it there.';
      side = groupsWith.map(k => { const all = v.items.filter(i => gOf(i) === k), n = all.filter(i => i.on).length, st = v.reviewed[k], cur = v.cur === k;
        return { k, label: G[k].label, hasSub: true, sub: st === 'approved' ? `Approved · ${n} changes` : st === 'skipped' ? 'Skipped' : cur ? 'Reviewing' : `${all.length} changes`, n: '', hasCb: false, hasStatus: true, editing: false, notEditing: true,
          stIcon: ic(st === 'approved' ? 'checkCircle' : st === 'skipped' ? 'minus' : cur ? 'dot' : 'circle', 13, 2), stTone: st === 'approved' ? 'var(--success)' : st === 'skipped' ? 'var(--fg-2)' : cur ? 'var(--primary-blue)' : 'var(--fg-3)',
          icon: ic(k === 'trash' ? 'trash' : 'folder', 13, 1.9), tone: k === 'trash' ? ink('var(--danger)') : 'var(--primary-blue)', bg: cur ? tint('var(--primary-blue)', 12) : 'transparent',
          ol: v.drag && v.over === k ? 'inset 0 0 0 2px ' + tint('var(--primary-blue)', 65) : 'none', pick: () => this.up({ cur: k, sel: (all[0] || {}).id }), startEdit: () => {}, dragOver: (e) => this.dOver(e, k), drop: (e) => this.dDrop(e, k) }; });
    }
    const nextGroup = () => groupsWith.find(k => !v.reviewed[k] && k !== v.cur) || v.cur;
    let cg = {};
    if (isC && G[v.cur]) { const k = v.cur, all = v.items.filter(i => gOf(i) === k), st = v.reviewed[k], ge = !!(v.edit && v.edit.g === k);
      const c = { move: all.filter(i => fits(i, 'move')).length, rename: all.filter(i => fits(i, 'rename')).length, copy: all.filter(i => i.copy).length, trash: all.filter(i => i.trash).length };
      cg = { path: k === 'trash' ? '' : 'Fall 2026 /', label: G[k].label, editing: ge, notEditing: !ge, canEdit: k !== 'trash', startEdit: () => this.up({ edit: { g: k }, editVal: G[k].label }),
        icon: ic(k === 'trash' ? 'trash' : 'folder', 15, 1.9), tone: k === 'trash' ? ink('var(--danger)') : 'var(--primary-blue)', tileBg: tint(k === 'trash' ? 'var(--danger)' : 'var(--primary-blue)', 12),
        summary: [`${all.length} changes`, c.move && `${c.move} moves`, c.rename && `${c.rename} renames`, c.copy && `${c.copy} copy`, c.trash && `${c.trash} to Trash · needs Touch ID`, `${all.filter(i => i.on).length} included`].filter(Boolean).join(' · '),
        hasStatus: !!st, status: st === 'approved' ? 'Approved' : 'Skipped', stIcon: ic(st === 'approved' ? 'check' : 'minus', 10, 3), stBg: st === 'approved' ? tint('var(--success)', 14) : 'color-mix(in srgb, var(--fg-1) 7%, transparent)', stFg: st === 'approved' ? ink('var(--success)') : 'var(--fg-2)' };
    }

    const poolSel = this.pool().filter(i => i.on), nTrash = poolSel.filter(i => i.trash).length, high = nTrash > 0;
    const nAppr = isC ? groupsWith.filter(k => v.reviewed[k] === 'approved').length : 0;
    let risk;
    if (isC && !nAppr) risk = { label: 'Nothing approved', icon: ic('circle', 10, 2.4), bg: 'color-mix(in srgb, var(--fg-1) 7%, transparent)', fg: 'var(--fg-2)', text: 'Approve folders one at a time. Nothing is applied until you press Apply.' };
    else if (high) risk = { label: 'High risk', icon: ic('alert', 11, 2.2), bg: tint('var(--danger)', 13), fg: ink('var(--danger)'), text: `Includes ${nTrash} ${nTrash === 1 ? 'item' : 'items'} to Trash, so approving needs Touch ID. Everything else stays inside ~/Documents/School.` };
    else risk = { label: 'Medium risk', icon: ic('move', 11, 2), bg: tint('var(--warning)', 15), fg: 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))', text: 'Moves, renames and copies inside ~/Documents/School. Nothing is deleted, and every change can be undone.' };
    const kbSum = poolSel.reduce((a, i) => a + i.kb, 0);
    const selSummary = isC ? `${nAppr} of ${groupsWith.length} folders approved · ${poolSel.length} changes` : `${poolSel.length} of ${v.items.length} selected · ${fmt(kbSum)}`;
    const nSel = poolSel.length, canApprove = nSel > 0;
    const approveLabel = isC ? (nAppr ? `Apply ${nAppr} ${nAppr === 1 ? 'Folder' : 'Folders'} · ${nSel}` : 'Apply') : nSel === v.items.length ? `Approve ${nSel} Changes` : `Approve ${nSel} of ${v.items.length}`;

    const onListKey = (e) => {
      if (v.edit) return; const i = flatIds.indexOf(v.sel);
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); const n = flatIds.length; if (!n) return; const j = i < 0 ? 0 : (i + (e.key === 'ArrowDown' ? 1 : -1) + n) % n; this.needScroll = true; this.up({ sel: flatIds[j] }); return; }
      const it = v.items.find(x => x.id === v.sel); if (!it) return;
      if (e.key === ' ') { e.preventDefault(); it.on = !it.on; this.forceUpdate(); }
      if (e.key === 'Enter') { e.preventDefault(); if (it.on && !it.trash) this.up({ edit: { id: it.id }, editVal: it.name }); }
    };

    let insp = { show: false, none: true };
    const si = v.items.find(i => i.id === v.sel);
    if (isB && si) { const o = op(si), O = OPS[o], g = gOf(si);
      insp = { show: true, none: false, opIcon: ic(O[0], 11, 2.2), opLabel: si.on ? O[2] : 'Not included', opBg: si.on ? tint(O[1] === 'var(--fg-2)' ? 'var(--fg-1)' : O[1], O[1] === 'var(--fg-2)' ? 7 : 13) : 'color-mix(in srgb, var(--fg-1) 6%, transparent)', opFg: si.on ? (O[1] === 'var(--fg-2)' ? 'var(--fg-1)' : ink(O[1])) : 'var(--fg-2)',
        cb: cb(si.on ? 'on' : 'off'), toggle: () => { si.on = !si.on; this.forceUpdate(); },
        thumb: si.kind === 'Audio' ? 'M4A · audio' : si.kind === 'Word document' ? 'DOCX preview' : si.kb === 0 ? 'Empty file' : 'PDF preview',
        name: si.name, lock: si.trash || !si.on, onName: (e) => { si.name = e.target.value; si.edited = true; this.forceUpdate(); }, renamed: si.name !== si.beforeName, was: si.beforeName,
        dest: !si.on ? 'Stays where it is' : si.trash ? 'Trash' : G[g].label + (si.sub ? ' / ' + si.sub : ''), destIcon: ic(si.trash ? 'trash' : 'folder', 12, 2), destTone: si.trash ? ink('var(--danger)') : 'var(--primary-blue)', openMenu: (e) => this.openMenu(e, si.id),
        before: '~/Documents/School/' + (si.beforeDir ? si.beforeDir + '/' : '') + si.beforeName,
        after: !si.on ? 'No change' : si.trash ? '~/.Trash/' + si.name : (si.copy ? 'Copy at ' : '') + '…/Fall 2026/' + G[g].label + '/' + (si.sub ? si.sub + '/' : '') + si.name, afterFg: si.trash && si.on ? ink('var(--danger)') : 'var(--fg-1)',
        why: si.why, facts: [{ k: 'Kind', v: si.kind }, { k: 'Size', v: fmt(si.kb) }, { k: 'Modified', v: si.mod + ', 2026' }] }; }

    let menu = { rows: [] };
    if (v.menu) { const it = v.items.find(i => i.id === v.menu.id); if (it) {
      const rows = [], pick = (fn) => (e) => { e.preventDefault(); fn(); this.up({ menu: null }); };
      order.filter(k => k !== 'trash' && G[k]).forEach(k => { const c = C.find(x => x.k === k), subs = c ? (it.copy ? [''].concat(c.subs) : c.subs) : [''];
        rows.push({ isHead: true, isItem: false, label: G[k].label });
        subs.forEach(sb => { const cur = !it.trash && it.course === k && it.sub === sb; rows.push({ isHead: false, isItem: true, label: sb || 'Folder root', icon: ic('folder', 12, 2), tone: 'var(--primary-blue)', fg: 'var(--fg-1)', mark: cur ? ic('check', 11, 2.6) : null, pick: pick(() => this.moveTo(it, k, sb)) }); }); });
      rows.push({ isHead: true, isItem: false, label: 'Other' });
      rows.push({ isHead: false, isItem: true, label: 'Move to Trash', icon: ic('trash', 12, 2), tone: ink('var(--danger)'), fg: ink('var(--danger)'), mark: it.trash ? ic('check', 11, 2.6) : null, pick: pick(() => this.moveTo(it, 'trash')) });
      rows.push({ isHead: false, isItem: true, label: 'Leave Where It Is', icon: ic('minus', 12, 2.2), tone: 'var(--fg-2)', fg: 'var(--fg-1)', mark: null, pick: pick(() => { it.on = false; }) });
      menu = { x: v.menu.x, y: v.menu.y, rows }; } }

    let banner = { show: false };
    if (v.banner) banner = { show: true, text: v.banner.text, undo: v.banner.kind === 'rev' && !!v.snap, icon: ic(v.banner.kind === 'rev' ? 'brain' : 'alert', 13, 1.9), tone: v.banner.kind === 'rev' ? ink('var(--primary-blue)') : 'var(--fg-2)', bg: v.banner.kind === 'rev' ? tint('var(--primary-blue)', 8) : 'color-mix(in srgb, var(--fg-1) 4%, transparent)' };

    const R = v.run || this.runInfo(), close = () => { clearInterval(this.iv); this.v = this.init(); this.forceUpdate(); };
    let sheet = { show: false };
    if (v.phase === 'auth') sheet = { show: true, isAuth: true, title: `AI Agent wants to apply ${R.n} changes`, text: `This includes ${R.trashed} ${R.trashed === 1 ? 'item' : 'items'} moved to Trash. Use Touch ID or enter your password to allow it.` };
    if (v.phase === 'applying') { const k = Math.min(R.n, Math.floor(v.p * R.n)); sheet = { show: true, isApply: true, count: `${k} of ${R.n}`, pct: Math.round(v.p * 100) + '%', now: 'Moving ' + (R.names[k] || R.names[R.names.length - 1] || '') }; }
    if (v.phase === 'done') sheet = { show: true, isResult: true, icon: ic('checkCircle', 18, 2), tone: 'var(--success)', title: `Applied ${R.n - (R.skip ? 1 : 0)} of ${R.n} changes`, time: '4.1s', hasFacts: true,
      facts: [{ k: 'Moved', v: String(R.moved - (R.skip ? 1 : 0)), c: 'var(--fg-1)' }, { k: 'Renamed', v: String(R.renamed), c: 'var(--fg-1)' }, { k: 'Copied', v: String(R.copied), c: 'var(--fg-1)' }, { k: 'To Trash', v: String(R.trashed), c: 'var(--fg-1)' }, ...(R.skip ? [{ k: 'Skipped', v: '1', c: 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))' }] : [])],
      text: R.skip ? `${R.skip} was open in Preview, so it stayed where it is. Close it and run the plan again to move it.` : 'Every change finished. The receipt lists each one.',
      btns: [{ label: 'Undo All', icon: xs.undo, run: close }, { label: 'Open Receipt', icon: ic('receipt', 11, 2), run: () => {} }, { label: 'Close', icon: null, run: close }] };
    if (v.phase === 'stopped') { const k = Math.floor(v.p * R.n); sheet = { show: true, isResult: true, icon: ic('stop', 16, 2), tone: 'var(--fg-2)', title: `Stopped after ${k} of ${R.n} changes`, time: '', hasFacts: false, text: `The ${k} finished changes are in the receipt and can be undone. The other ${R.n - k} were not started.`, btns: [{ label: 'Undo Finished', icon: xs.undo, run: close }, { label: 'Open Receipt', icon: ic('receipt', 11, 2), run: () => {} }, { label: 'Close', icon: null, run: close }] }; }
    if (v.phase === 'declined') sheet = { show: true, isResult: true, icon: ic('x', 16, 2.4), tone: 'var(--fg-2)', title: 'Plan cancelled', time: '', hasFacts: false, text: 'Nothing changed on disk. The plan stays in this session if you want it back.', btns: [{ label: 'Reopen Plan', icon: null, run: () => this.up({ phase: 'review' }) }] };

    const allOpen = order.every(k => !G[k] || G[k].open);
    const sugg = ["Don't trash anything. Put duplicates in a folder.", 'Use short folder names, like PHYS 210.'].map(t => ({ text: t, pick: (e) => { e.preventDefault(); this.applyRev(t); } }));
    const listEmpty = (v.view === 'list') && ((isA || isC) ? !drows.some(r => r.isItem) && (isC || !drows.length) : !crows.length);

    return {
      rootRef: this.rootRef, listRef: this.listRef, editRef: this.editRef, s, xs, isB, isC,
      anim: rm ? 'none' : 'prRise 200ms var(--ease-smooth)', fade: rm ? 'none' : 'prFade 150ms ease-out', spinAnim: rm ? 'none' : 'prSpin .8s linear infinite',
      steps: stepsOut, views, chips, q: v.q, onQ: (e) => this.up({ q: e.target.value }),
      filterHint: v.view === 'tree' ? 'Click a file to find it on both sides' : 'Drag rows onto a folder · ⏎ renames · Space includes or excludes',
      showExpand: isA && v.view === 'list', expandLabel: allOpen ? 'Collapse All' : 'Expand All', expandAll: () => { order.forEach(k => { if (G[k]) G[k].open = !allOpen; }); this.forceUpdate(); },
      banner, undoRev: () => { if (!v.snap) return; const o = JSON.parse(v.snap); this.up({ items: o.items, groups: o.groups, snap: null, banner: null }); }, closeBanner: () => this.up({ banner: null }),
      showSide: isB || isC, sideW: isB ? '232px' : '248px', side, sideTitle, sideNote, sideFoot, cg,
      skipGroup: () => { v.reviewed[v.cur] = 'skipped'; this.up({ cur: nextGroup() }); }, approveGroup: () => { v.reviewed[v.cur] = 'approved'; this.up({ cur: nextGroup() }); },
      showDiff: (isA || isC) && v.view === 'list' && !listEmpty, showCompact: isB && v.view === 'list' && !listEmpty, showTrees,
      drows, crows, trees, allCb: cb(allState), allToggle, compactTitle: isB && v.bGroup !== 'all' ? G[v.bGroup].label : 'All Changes', compactNote: `${crows.length} shown`,
      isEmpty: listEmpty, emptyText: q ? `No changes match “${v.q}”.` : 'No changes of this type here.',
      onListKey, stop: stopE, dragEnd: () => this.up({ drag: null, over: null }),
      editVal: v.editVal, onEditVal: (e) => this.up({ editVal: e.target.value }), onEditKey: (e) => { e.stopPropagation(); if (e.key === 'Enter') { e.preventDefault(); this.commitEdit(); } if (e.key === 'Escape') { e.preventDefault(); this.up({ edit: null }); } }, commitEdit: this.commitEdit,
      insp, menuOpen: !!v.menu && menu.rows.length > 0, menu, closeMenu: () => this.up({ menu: null }),
      risk, selSummary,
      rev: v.rev, onRev: (e) => this.up({ rev: e.target.value }), onRevKey: (e) => { if (e.key === 'Enter' && v.rev.trim()) { e.preventDefault(); this.applyRev(v.rev.trim()); } },
      revOn: () => this.up({ revFocus: true }), revOff: () => setTimeout(() => this.up({ revFocus: false }), 150), revising: v.revising,
      revPh: v.revising ? 'Revising the plan…' : 'Tell the agent what to change in the plan…', revStroke: v.revFocus ? tint('var(--primary-blue)', 52) : 'var(--glass-stroke)',
      revIcon: v.revising ? h('span', { style: { width: 12, height: 12, borderRadius: '50%', border: '1.6px solid ' + tint('var(--primary-blue)', 25), borderTopColor: 'var(--primary-blue)', animation: rm ? 'none' : 'prSpin .8s linear infinite', boxSizing: 'border-box', display: 'inline-block' } }) : ic('brain', 13, 1.8),
      sendRev: () => { if (v.rev.trim()) this.applyRev(v.rev.trim()); }, revSendBg: v.rev.trim() ? 'var(--primary-blue)' : 'color-mix(in srgb, var(--fg-1) 8%, transparent)', revSendFg: v.rev.trim() ? '#fff' : 'var(--fg-3)',
      showSugg: v.revFocus && !v.rev && !v.revising, sugg,
      cancelPlan: () => this.up({ phase: 'declined' }),
      approve: () => { if (!canApprove) return; if (high) this.up({ phase: 'auth', run: this.runInfo() }); else this.startApply(0); },
      approveLabel, approveIcon: ic(high && (!isC || nAppr) ? 'finger' : 'check', 13, 2), approveTone: high && (!isC || nAppr) ? ink('var(--danger)') : 'var(--fg-1)', approveOp: canApprove ? 1 : 0.45,
      sheet, finger: ic('finger', 30, 1.6), touch: () => this.startApply(0), authCancel: () => this.up({ phase: 'review' }), stopApply: () => { clearInterval(this.iv); this.up({ phase: 'stopped' }); },
    };
  }
}
```
