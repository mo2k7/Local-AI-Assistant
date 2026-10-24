# Document viewer (variant a) — logic and state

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
v = { msgs: [], active: null, fk: 0, edit: null, before: false, sel: null, quote: null, draft: '', focus: false, toast: null, page: 1 };
```

## Methods

`up` · `rootRef` · `docRef` · `chatRef` · `inRef` · `componentDidMount` · `componentWillUnmount` · `k` · `componentDidUpdate` · `demo` · `scrollTo` · `flash` · `ask` · `cite` · `ic` · `renderVals`

## Icons used (prototype glyph keys → see foundations/icons.md for SF Symbol names)

`brain` · `note` · `open` · `up` · `arrow` · `x` · `check` · `search` · `hl` · `doc`

## Full logic source

The complete behaviour (timings, state transitions, derived copy) is in the prototype logic below. Read it as a behaviour spec, not code to port.

```js
class Component extends DCLogic {
  static P = {
    brain: [['path', { d: 'M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1s1.8-.4 2.3-1c.5.3 1.1.5 1.7.5a2.6 2.6 0 0 0 2.3-2.9c.7-.4 1.2-1.2 1.2-2.1 0-.8-.3-1.5-.7-2.1.4-.5.7-1.2.7-1.9a2.6 2.6 0 0 0-2.2-2.6C17.6 5 16.5 4 15 4c-.8 0-1.6.3-2.1.8A2.8 2.8 0 0 0 12 4.5a2.8 2.8 0 0 0-.9.3C10.6 4.3 9.8 4 9 4z' }], ['path', { d: 'M12 5v14', opacity: 0.5 }]],
    note: [['rect', { x: 4, y: 4, width: 16, height: 16, rx: 2.5 }], ['path', { d: 'M8 9h8M8 13h5' }]],
    open: [['path', { d: 'M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6' }]],
    up: [['path', { d: 'm18 15-6-6-6 6' }]], down: [['path', { d: 'm6 9 6 6 6-6' }]],
    arrow: [['path', { d: 'M12 19V5M5 12l7-7 7 7' }]],
    x: [['path', { d: 'M18 6 6 18M6 6l12 12' }]],
    check: [['path', { d: 'M20 6 9 17l-5-5' }]],
    search: [['circle', { cx: 11, cy: 11, r: 7.5 }], ['path', { d: 'm20.5 20.5-4.2-4.2' }]],
    hl: [['path', { d: 'm9 11-6 6v3h9l3-3' }], ['path', { d: 'm22 12-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4' }]],
    doc: [['path', { d: 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z' }], ['path', { d: 'M14 2v4a2 2 0 0 0 2 2h4' }]],
  };
  v = { msgs: [], active: null, fk: 0, edit: null, before: false, sel: null, quote: null, draft: '', focus: false, toast: null, page: 1 };
  up(o) { Object.assign(this.v, o); this.forceUpdate(); }
  rootRef = (el) => { this.root = el; };
  docRef = (el) => { this.doc = el; };
  chatRef = (el) => { this.chat = el; };
  inRef = (el) => { this.inp = el; };
  componentDidMount() { this.key = this.k(); import('./doc-data.js').then(m => { this.D = m; this.demo(this.props.demo); }); }
  componentWillUnmount() { clearInterval(this.iv); clearTimeout(this.tt); clearTimeout(this.rt); }
  k() { return String(this.props.demo) + '|' + String(this.props.demoKey); }
  componentDidUpdate() {
    const k = this.k(); if (k !== this.key && this.D) { this.key = k; this.demo(this.props.demo); return; }
    if (this.pinChat && this.chat) { this.pinChat = false; this.chat.scrollTop = this.chat.scrollHeight; }
  }
  demo(n) {
    clearInterval(this.iv); clearTimeout(this.rt);
    Object.assign(this.v, { msgs: [], active: null, edit: null, before: false, sel: null, quote: null, draft: '', toast: null, page: 1 });
    const full = (key) => { const qa = this.D.QA[key]; this.v.msgs.push({ role: 'user', text: qa.q }, { role: 'agent', key, segs: qa.a, n: 9999, phase: 'done', pages: qa.pages, edit: !!qa.edit }); };
    if (n === 'answer') { full('mid'); this.v.active = 'p4-mt'; }
    if (n === 'select') { full('grade'); this.v.sel = { pid: 'p5-late', text: 'Late assignments lose 10% of their mark for each day late, up to three days.', fake: true }; }
    if (n === 'quote') { this.v.msgs.push({ role: 'user', text: 'What does this mean for me?', quote: 'If you miss Midterm 1 for an illness or emergency, tell the instructor within 48 hours. Its weight moves to the final exam.', qp: 5 }, { role: 'agent', segs: [[this.D.EXPLAIN['p5-miss']], ['p5-miss', 5]], n: 9999, phase: 'done', pages: [5] }); this.v.active = 'p5-miss'; }
    if (n === 'edit' || n === 'saved') { full('annotate'); this.v.edit = n === 'edit' ? 'pending' : 'saved'; }
    this.forceUpdate(); this.pinChat = true;
    setTimeout(() => { if (this.v.active) this.scrollTo(this.v.active); else if (this.v.sel) this.scrollTo(this.v.sel.pid, true); else if (this.v.edit) this.scrollTo('p4-a1'); else if (this.doc) this.doc.scrollTop = 0; }, 60);
  }
  scrollTo(pid, placeSel) {
    if (!this.doc) return; const el = this.doc.querySelector(`[data-pid="${pid}"]`); if (!el) return;
    let top = 0, e = el; while (e && e !== this.doc) { top += e.offsetTop; e = e.offsetParent; }
    this.doc.scrollTop = Math.max(0, top - 90);
    const pg = el.closest('[data-page]'); if (pg) this.up({ page: +pg.getAttribute('data-page') });
    if (placeSel && this.root) setTimeout(() => { const R = this.root.getBoundingClientRect(), sc = R.width / 1100, b = el.getBoundingClientRect(); this.up({ sel: { ...this.v.sel, x: (b.left - R.left) / sc + 20, y: (b.top - R.top) / sc - 40 } }); }, 30);
  }
  flash(t) { clearTimeout(this.tt); this.up({ toast: t }); this.tt = setTimeout(() => this.up({ toast: null }), 2200); }
  ask(text, quote) {
    const D = this.D, t = text.toLowerCase(); let key = null, segs, pages;
    if (quote) { segs = D.EXPLAIN[quote.pid] ? [[D.EXPLAIN[quote.pid]], [quote.pid, quote.p]] : [[`That passage is on page ${quote.p}. In short, it’s part of the syllabus’s rules for this course; ask something more specific and I’ll answer from the rest of the document.`], [quote.pid, quote.p]]; pages = [quote.p]; }
    else {
      key = /highlight|annotat|deadline|mark/.test(t) ? 'annotate' : /midterm|exam/.test(t) ? 'mid' : /grade|weight|worth|calculat/.test(t) ? 'grade' : /late|extension/.test(t) ? 'late' : null;
      if (key) { segs = D.QA[key].a; pages = D.QA[key].pages; } else { segs = [['I couldn’t find that in this syllabus. It covers the schedule, grading, course policies and resources; ask about one of those.']]; pages = [1, 2, 3, 4, 5, 6]; }
    }
    const m = { role: 'agent', key, segs, n: 0, phase: 'read', pages, edit: key === 'annotate' };
    this.v.msgs.push({ role: 'user', text, quote: quote ? quote.text : null, qp: quote ? quote.p : null }, m);
    this.up({ draft: '', quote: null, sel: null }); this.pinChat = true;
    clearInterval(this.iv); clearTimeout(this.rt);
    this.rt = setTimeout(() => {
      m.phase = 'stream'; const total = segs.reduce((a, s) => a + (s.length === 1 ? s[0].length : 0), 0);
      this.iv = setInterval(() => { m.n += 7; this.pinChat = true; if (m.n >= total) { m.n = 9999; m.phase = 'done'; clearInterval(this.iv); if (m.edit) this.v.edit = 'pending'; const c = segs.find(s => s.length === 2); if (c && !m.edit) this.cite(c[0]); } this.forceUpdate(); }, this.props.reduceMotion ? 1 : 28);
    }, 650);
  }
  cite(pid) { this.up({ active: pid, fk: this.v.fk + 1 }); this.scrollTo(pid); }
  ic(n, sz, sw) { const h = React.createElement; return h('svg', { width: sz, height: sz, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: sw, strokeLinecap: 'round', strokeLinejoin: 'round', style: { flex: 'none', display: 'block' } }, Component.P[n].map((e, k) => h(e[0], { key: k, ...e[1] }))); }

  renderVals() {
    const h = React.createElement, v = this.v, D = this.D, rm = !!this.props.reduceMotion;
    const vr = this.props.variant || 'a', isA = vr === 'a', isB = vr === 'b', isC = vr === 'c';
    const ic = (n, z, w) => this.ic(n, z || 12, w || 2), tint = (c, p) => `color-mix(in srgb, ${c} ${p}%, transparent)`, ink = c => `color-mix(in srgb, ${c} 75%, var(--fg-1))`;
    const base = { rootRef: this.rootRef, docRef: this.docRef, chatRef: this.chatRef, inRef: this.inRef, isA, isB, isC, rm, anim: rm ? 'none' : 'dvRise 220ms var(--ease-smooth)',
      i: { note: ic('note', 12, 2), open: ic('open', 12, 2), up: ic('up', 12, 2.4), down: ic('down', 12, 2.4), arrow: ic('arrow', 12, 2.4), x: ic('x', 9, 2.6), check: ic('check', 12, 2.6), brain: ic('brain', 14, 1.9), brainSm: ic('brain', 12, 2), noteSm: ic('note', 11, 2.2) } };
    if (!D) return { ...base, fileTitle: 'Syllabus-PHYS210.pdf', fileSub: 'Opening…', pages: [], msgs: [], thumbs: [], sugg: [], suggMore: [], editBar: { show: false }, selBar: { show: false }, toast: { show: false } };
    const last = [...v.msgs].reverse().find(m => m.role === 'agent');
    const markN = {}; if (isC && last && last.phase === 'done') { let k = 0; last.segs.forEach(s => { if (s.length === 2 && !markN[s[0]]) markN[s[0]] = ++k; }); }
    const showEdit = (v.edit === 'pending' && !v.before) || v.edit === 'saved';
    const pages = D.PAGES.map((blocks, pi) => ({ n: pi + 1,
      sticky: { show: pi === 0 && showEdit, text: D.STICKY, bg: v.edit === 'saved' ? '#FFE680' : 'rgba(255,230,128,.7)', bd: v.edit === 'saved' ? 'none' : '1.5px dashed #C98C00' },
      blocks: blocks.map(b => {
        const act = v.active === b.id, ed = showEdit && D.EDIT_PIDS.includes(b.id), selF = v.sel && v.sel.fake && v.sel.pid === b.id;
        return { id: b.id, isTitle: b.k === 'title', isSub: b.k === 'sub', isH: b.k === 'h', isP: b.k === 'p', isUl: b.k === 'ul', isKv: b.k === 'kv', isTable: b.k === 'table', isRow: b.k === 'row',
          text: b.text || '', items: b.items || [], rows: (b.rows || []).map(r => ({ k: r[0], v: r[1] })), when: b.when, what: b.what,
          trs: b.k === 'table' ? [b.head, ...b.rows].map((r, k) => ({ cells: r, bt: k ? '0.5px solid #ccc' : 'none', w: k ? 400 : 700 })) : [],
          hasTag: ed && v.edit === 'pending', tag: 'Proposed',
          bg: act ? 'rgba(0,122,255,.13)' : selF ? 'rgba(0,122,255,.22)' : ed ? (v.edit === 'saved' ? 'rgba(255,214,10,.5)' : 'rgba(255,214,10,.25)') : 'transparent',
          sh: act ? '0 0 0 2px rgba(0,122,255,.35)' : 'none', ol: ed && v.edit === 'pending' ? '1.5px dashed rgba(201,140,0,.85)' : 'none',
          anim: act && !rm ? `dvFlash ${600 + (v.fk % 2)}ms ease-out` : 'none',
          hasMark: !!markN[b.id], mark: String(markN[b.id] || ''), markClick: () => this.cite(b.id) };
      }) }));
    const msgs = v.msgs.map(m => {
      if (m.role === 'user') return { isUser: true, isAgent: false, text: m.text, hasQuote: !!m.quote, quote: m.quote ? `p. ${m.qp} · “${m.quote.length > 160 ? m.quote.slice(0, 157) + '…' : m.quote}”` : '' };
      let left = m.n, k = 0; const segs = [], seen = {};
      for (const s of m.segs) {
        if (s.length === 1) { if (left <= 0) break; const t = s[0].slice(0, left); left -= s[0].length; segs.push({ isText: true, isCite: false, t }); }
        else if (left > 0 || m.phase === 'done') { const pid = s[0], p = s[1], num = seen[pid] || (seen[pid] = ++k), on = v.active === pid;
          segs.push({ isText: false, isCite: true, label: isC && m === last ? `${num} · p. ${p}` : `p. ${p}`, tip: 'Show on page ' + p, bg: on ? 'var(--primary-blue)' : tint('var(--primary-blue)', 13), fg: on ? '#fff' : ink('var(--primary-blue)'), on: () => this.cite(pid) }); }
      }
      const reading = m.phase === 'read';
      const quotes = isB && m.phase === 'done' ? [...new Set(m.segs.filter(s => s.length === 2).map(s => s[0]))].map(pid => { const pi = D.PAGES.findIndex(pg => pg.some(b => b.id === pid)), b = D.PAGES[pi].find(x => x.id === pid); const t = b.text || (b.when ? b.when + ' · ' + b.what : b.rows ? b.rows.map(r => r.join(' ')).slice(0, 3).join(' · ') : b.head ? b.rows.map(r => r[0] + ' ' + r[1]).join(' · ') : ''); return { p: pi + 1, t: t.length > 180 ? t.slice(0, 177) + '…' : t, on: () => this.cite(pid) }; }) : [];
      const res = m.edit && m.phase === 'done' && v.edit && v.edit !== 'pending';
      return { isUser: false, isAgent: true, tool: reading ? `Reading page${m.pages.length > 1 ? 's' : ''} ${m.pages.join(', ')}…` : `Read page${m.pages.length > 1 ? 's' : ''} ${m.pages.join(', ')}`,
        toolIcon: reading ? h('span', { style: { width: 10, height: 10, borderRadius: '50%', border: '1.6px solid ' + tint('var(--status-tool-call)', 25), borderTopColor: 'var(--status-tool-call)', animation: rm ? 'none' : 'dvSpin .8s linear infinite', boxSizing: 'border-box', display: 'inline-block' } }) : ic('doc', 11, 2), toolTone: reading ? 'var(--status-tool-call)' : 'var(--fg-2)',
        hasText: !reading, segs, caret: m.phase === 'stream' ? h('span', { style: { display: 'inline-block', width: 2, height: '1em', background: 'var(--primary-blue)', verticalAlign: '-2px', marginLeft: 2 } }) : null,
        hasQuotes: quotes.length > 0, quotes, hasCard: m.edit && m.phase === 'done' && v.edit === 'pending',
        hasResult: res, res: v.edit === 'saved' ? 'Saved “Syllabus-PHYS210 (annotated).pdf” next to the original' : 'Discarded. The PDF is unchanged.', resIcon: ic(v.edit === 'saved' ? 'check' : 'x', 11, 2.6), resFg: v.edit === 'saved' ? ink('var(--success)') : 'var(--fg-2)' };
    });
    const asked = new Set(v.msgs.filter(m => m.key).map(m => m.key));
    const SUG = [['mid', 'search', 'Midterm'], ['grade', 'search', 'Grading'], ['late', 'search', 'Late policy'], ['annotate', 'hl', 'Highlight deadlines']];
    const sugg = SUG.map(([k, icn, short]) => ({ q: D.QA[k].q, short, icon: ic(icn, 13, 1.9), on: () => this.ask(D.QA[k].q) }));
    const busy = v.msgs.some(m => m.phase && m.phase !== 'done');
    const editBar = v.edit === 'pending' ? { show: true, toggle: true, text: '7 proposed changes: 6 highlights on page 4 and a note on page 1. Nothing is saved until you allow it.', icon: ic('hl', 13, 2), tone: 'color-mix(in srgb, var(--warning) 62%, var(--fg-1))', bg: tint('var(--warning)', 9) }
      : v.edit === 'saved' ? { show: true, toggle: false, text: 'Showing the annotated copy. The original PDF is unchanged.', icon: ic('check', 13, 2.6), tone: 'var(--success)', bg: tint('var(--success)', 8) } : { show: false };
    const seg2 = (label, on, f) => ({ label, bg: on ? 'var(--input-bg)' : 'transparent', sh: on ? '0 1px 2px rgba(0,0,0,.1)' : 'none', fg: on ? 'var(--fg-1)' : 'var(--fg-2)', on: f });
    const qp = v.quote ? v.quote.p : 0;
    return { ...base,
      fileTitle: D.FILE.name, fileSub: `${D.FILE.path} · ${D.FILE.pages} pages · ${D.FILE.size} · read only`,
      thumbs: D.PAGES.map((_, k) => ({ n: String(k + 1), ring: v.page === k + 1 ? '2px var(--primary-blue)' : '0.5px rgba(0,0,0,.12)', fg: v.page === k + 1 ? 'var(--fg-1)' : 'var(--fg-2)', mark: showEdit && k === 3 ? '#FFD60A' : '#E2E4E8', go: () => { this.v.page = k + 1; this.scrollTo(D.PAGES[k][0].id); this.forceUpdate(); } })),
      curPage: String(v.page), prevPage: () => { const p = Math.max(1, v.page - 1); this.v.page = p; this.scrollTo(D.PAGES[p - 1][0].id); this.forceUpdate(); }, nextPage: () => { const p = Math.min(6, v.page + 1); this.v.page = p; this.scrollTo(D.PAGES[p - 1][0].id); this.forceUpdate(); },
      pageW: isB ? '540px' : isC ? '470px' : '490px', chatW: isB ? '390px' : '370px', pages,
      onDocScroll: () => { const d = this.doc; if (!d) return; const ps = d.querySelectorAll('[data-page]'); let cur = 1; ps.forEach(p => { if (p.offsetTop - d.scrollTop < d.clientHeight * 0.45) cur = +p.getAttribute('data-page'); }); if (cur !== v.page) this.up({ page: cur }); if (v.sel && !v.sel.fake) this.up({ sel: null }); },
      onSelect: () => { const s = window.getSelection(); const t = s ? String(s).trim() : ''; if (t.length < 4 || !this.root) { if (v.sel && !v.sel.fake) this.up({ sel: null }); return; }
        const node = s.anchorNode && (s.anchorNode.nodeType === 1 ? s.anchorNode : s.anchorNode.parentElement), blk = node && node.closest('[data-pid]'); if (!blk) return;
        const pid = blk.getAttribute('data-pid'), p = D.PAGES.findIndex(pg => pg.some(b => b.id === pid)) + 1, R = this.root.getBoundingClientRect(), sc = R.width / 1100, rr = s.getRangeAt(0).getBoundingClientRect();
        this.up({ sel: { pid, p, text: t, x: Math.min(1100 - 250, (rr.left - R.left) / sc), y: Math.max(56, (rr.top - R.top) / sc - 40) } }); },
      selBar: v.sel && v.sel.x !== undefined ? { show: true, x: v.sel.x + 'px', y: v.sel.y + 'px' } : { show: false },
      askSel: (e) => { e.preventDefault(); const s = v.sel, p = s.p || (D.PAGES.findIndex(pg => pg.some(b => b.id === s.pid)) + 1); this.up({ quote: { pid: s.pid, p, text: s.text }, sel: null }); setTimeout(() => this.inp && this.inp.focus(), 20); },
      noteSel: (e) => { e.preventDefault(); this.up({ sel: null }); this.flash('Saved the passage to Notes · PHYS 210'); },
      noteDoc: () => this.flash('Saved a summary of this PDF to Notes · PHYS 210'), openPreview: () => this.flash('Opened in Preview'),
      editBar, ba: [seg2('Before', v.before, () => this.up({ before: true })), seg2('After', !v.before, () => this.up({ before: false }))],
      isEmpty: !v.msgs.length, sugg, msgs, showMore: v.msgs.length > 0 && !busy && SUG.some(s => !asked.has(s[0])), suggMore: sugg.filter((_, k) => !asked.has(SUG[k][0])),
      editCard: { risk: 'low', tool: 'Files', icon: 'folderPlus', title: 'Save an annotated copy', sentence: 'Save a copy of the syllabus with 6 deadlines highlighted and a note on page 1.', blockLabel: 'Exact action', block: ['Highlight 6 lines on page 4', 'Add a note on page 1', 'Save as ~/Documents/School/PHYS 210/Syllabus-PHYS210 (annotated).pdf'], target: '~/Documents/School/PHYS 210', then: 'A new PDF appears next to the original. The original isn’t changed.', undo: 'Delete the copy to undo.', canUndo: true, perm: 'granted folder access to ~/Documents', why: 'You asked me to highlight the graded deadlines.', step: 'Document chat · Syllabus-PHYS210.pdf' },
      onEdit: (dec) => { this.up({ edit: dec === 'once' || dec === 'always' ? 'saved' : 'discarded', before: false }); if (dec === 'once' || dec === 'always') this.flash('Saved Syllabus-PHYS210 (annotated).pdf'); },
      hasQuote: !!v.quote, quotePage: String(qp), quoteText: v.quote ? (v.quote.text.length > 140 ? v.quote.text.slice(0, 137) + '…' : v.quote.text) : '', clearQuote: () => this.up({ quote: null }),
      draft: v.draft, onDraft: (e) => this.up({ draft: e.target.value }), onKey: (e) => { if (e.key === 'Enter' && !busy) { e.preventDefault(); const t = v.draft.trim() || (v.quote ? 'What does this mean for me?' : ''); if (t) this.ask(t, v.quote); } },
      send: () => { if (busy) return; const t = v.draft.trim() || (v.quote ? 'What does this mean for me?' : ''); if (t) this.ask(t, v.quote); },
      fOn: () => this.up({ focus: true }), fOff: () => this.up({ focus: false }), fieldBd: v.focus ? tint('var(--primary-blue)', 52) : 'var(--glass-stroke)',
      ph: v.quote ? 'Ask about the selected passage…' : 'Ask about Syllabus-PHYS210.pdf…',
      sendBg: v.draft.trim() || v.quote ? 'var(--primary-blue)' : 'color-mix(in srgb, var(--fg-1) 8%, transparent)', sendFg: v.draft.trim() || v.quote ? '#fff' : 'var(--fg-3)',
      toast: v.toast ? { show: true, text: v.toast } : { show: false, text: '' },
    };
  }
}
```
