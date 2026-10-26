'use strict';
(() => {
  const KEY = 'ai-agent.desktop-reliability.preferences.v1';
  const THEME_KEY = 'ai-agent.desktop-reliability.theme';
  const defaults = Object.freeze({surface:'workspace-panel',finish:'native',density:'comfortable',overload:'bounded-queue',diagnostics:'session',inspector:true,outputs:true,terminal:true,reducedMotion:false});
  const allowed = {surface:['workspace-panel','panel-first','workspace'],finish:['native','glass'],density:['comfortable','compact'],overload:['bounded-queue','busy'],diagnostics:['session','opt-in']};
  const names = {surface:{'workspace-panel':'Native workspace with a compact summonable panel','panel-first':'Panel-first assistant',workspace:'Native workspace only'},finish:{native:'calm native surfaces',glass:'restrained glass surfaces'},density:{comfortable:'comfortable density',compact:'compact density'},overload:{'bounded-queue':'a small bounded queue',busy:'immediate Busy when capacity is full'},diagnostics:{session:'session-only diagnostic counts and timings','opt-in':'explicitly retained local diagnostic metadata'}};
  const form = document.querySelector('#preferences');
  const status = document.querySelector('#action-status');
  const badge = document.querySelector('#save-state');
  const preview = document.querySelector('#desktop-preview');
  let currentTab = 'timeline';
  let saved = null;
  function sanitize(raw) {
    const result = {...defaults};
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return result;
    for (const [key, values] of Object.entries(allowed)) if (values.includes(raw[key])) result[key] = raw[key];
    for (const key of ['inspector','outputs','terminal','reducedMotion']) if (typeof raw[key] === 'boolean') result[key] = raw[key];
    return result;
  }
  function read() {
    const p = {};
    for (const key of Object.keys(allowed)) p[key] = form.elements[key].value;
    for (const key of ['inspector','outputs','terminal','reducedMotion']) p[key] = form.elements[key].checked;
    return sanitize(p);
  }
  function apply(p) {
    for (const key of Object.keys(allowed)) form.elements[key].value = p[key];
    for (const key of ['inspector','outputs','terminal','reducedMotion']) form.elements[key].checked = p[key];
    render();
  }
  function description(p) {
    const extras = [['inspector','persistent inspector'],['outputs','output shortcuts'],['terminal','terminal tab'],['reducedMotion','minimal animation']].filter(([key])=>p[key]).map(([,label])=>label);
    return `${names.surface[p.surface]}, ${names.finish[p.finish]}, ${names.density[p.density]}. Overload uses ${names.overload[p.overload]}; diagnostics use ${names.diagnostics[p.diagnostics]}. Presentation priorities: ${extras.length ? extras.join(', ') : 'none selected'}.`;
  }
  function showTab(tab) {
    currentTab = tab;
    document.querySelector('#mock-timeline').hidden = tab !== 'timeline';
    document.querySelector('#mock-terminal').hidden = tab !== 'terminal';
    for (const button of document.querySelectorAll('[data-tab]')) {
      button.classList.toggle('active', button.dataset.tab === tab);
      button.setAttribute('aria-pressed', String(button.dataset.tab === tab));
    }
  }
  function render() {
    const p = read();
    document.querySelector('#brief-summary').textContent = description(p);
    preview.classList.toggle('compact',p.density==='compact');
    preview.classList.toggle('glass',p.finish==='glass');
    preview.classList.toggle('panel-first',p.surface==='panel-first');
    preview.classList.toggle('workspace-only',p.surface==='workspace');
    preview.classList.toggle('no-inspector',!p.inspector);
    preview.classList.toggle('no-outputs',!p.outputs);
    preview.classList.toggle('no-terminal',!p.terminal);
    if (!p.terminal && currentTab==='terminal') showTab('timeline');
    document.documentElement.style.scrollBehavior = p.reducedMotion ? 'auto' : '';
    document.documentElement.dataset.reducedMotion = String(p.reducedMotion);
    badge.textContent = saved && JSON.stringify(saved) === JSON.stringify(p) ? 'Saved in this browser' : 'Unsaved planning preferences';
    const changed = Object.keys(defaults).filter(key=>p[key]!==defaults[key]).length;
    document.querySelector('#decision-count').textContent = changed ? `${changed} changed from defaults` : 'Recommended defaults';
  }
  function announce(message) { status.textContent = message; }
  function exportData(kind) {
    const p = read();
    const payload = {schemaVersion:1,kind:'planning-preferences',project:'AI Agent Mac desktop reliability',baseRevision:'297eb54',exportedAt:new Date().toISOString(),preferences:p,summary:description(p),constraints:['Mac desktop only','Separate branch; never merge main','No permission changes or task execution from this page','Preserve exact approvals, sandbox and audit-before-act','P2/P5/P8 capabilities remain dependency-gated'],performanceTargets:{status:'proposed-not-measured',summonP95Ms:100,localStopMs:50,controlP95Ms:100,controlP99Ms:250,eventLoopP99Ms:50,historyEncodedBytes:262144}};
    const md = `# AI Agent desktop planning preferences\n\n${payload.summary}\n\n## Required constraints\n\n${payload.constraints.map(x=>`- ${x}`).join('\n')}\n\n## Acceptance targets (not measured)\n\n- Warm summon p95: 100 ms\n- Local Stop feedback: 50 ms\n- Control response p95/p99: 100/250 ms\n- Event-loop lag p99: 50 ms\n- Encoded history page: 256 KiB\n\nSaving or exporting this brief does not change the app, approve implementation, or grant permissions.\n\nExported: ${payload.exportedAt}\n`;
    const blob = new Blob([kind==='json' ? JSON.stringify(payload,null,2)+'\n' : md],{type:kind==='json'?'application/json':'text/markdown;charset=utf-8'});
    const url=URL.createObjectURL(blob); const a=document.createElement('a');a.href=url;a.download=`desktop-reliability-preferences.${kind==='json'?'json':'md'}`;document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
    announce(`${kind==='json'?'JSON':'Markdown'} export downloaded. No app permissions changed.`);
  }
  form.addEventListener('change',()=>{render();announce('Preview updated. Save or export to keep these planning preferences.');});
  document.querySelector('#save').addEventListener('click',()=>{
    try { const p=read();localStorage.setItem(KEY,JSON.stringify({schemaVersion:1,preferences:p}));saved=p;render();announce('Planning preferences saved in this browser. Nothing was executed.'); }
    catch { announce('Browser storage is unavailable. Use Export to keep your preferences.'); }
  });
  document.querySelector('#reset').addEventListener('click',()=>{
    saved=null;try{localStorage.removeItem(KEY);}catch{ /* Form remains usable without storage. */ }
    apply({...defaults});badge.textContent='Recommended defaults';announce('Preferences reset to the recommended defaults.');
  });
  document.querySelector('#export-json').addEventListener('click',()=>exportData('json'));
  document.querySelector('#export-md').addEventListener('click',()=>exportData('md'));
  for (const b of document.querySelectorAll('[data-tab]')) b.addEventListener('click',()=>showTab(b.dataset.tab));
  const themeButton=document.querySelector('#theme');const themes=['system','light','dark'];let theme='system';
  function setTheme(value){theme=value;document.documentElement.dataset.theme=value;themeButton.textContent=`Appearance: ${value[0].toUpperCase()+value.slice(1)}`;}
  themeButton.addEventListener('click',()=>{setTheme(themes[(themes.indexOf(theme)+1)%themes.length]);try{localStorage.setItem(THEME_KEY,theme);}catch{}});
  try {const t=localStorage.getItem(THEME_KEY);if(themes.includes(t))setTheme(t);const raw=localStorage.getItem(KEY);if(raw&&raw.length<=10000){const parsed=JSON.parse(raw);if(parsed.schemaVersion===1){saved=sanitize(parsed.preferences);apply(saved);}}}
  catch {announce('Saved preferences could not be loaded. Recommended defaults are available.');}
  render();if(!saved)badge.textContent='Recommended defaults';showTab('timeline');
  if ('IntersectionObserver' in window){const observer=new IntersectionObserver(entries=>{for(const entry of entries)if(entry.isIntersecting){for(const a of document.querySelectorAll('nav a')){if(a.hash===`#${entry.target.id}`)a.setAttribute('aria-current','location');else a.removeAttribute('aria-current');}}},{rootMargin:'-10% 0px -70% 0px'});document.querySelectorAll('main section').forEach(s=>observer.observe(s));}
})();
