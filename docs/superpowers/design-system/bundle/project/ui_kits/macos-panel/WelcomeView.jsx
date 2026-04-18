/* global React, Icon */
const { useMemo } = React;

function greeting() {
  const h = new Date().getHours();
  if (h < 12) return 'Good morning';
  if (h < 18) return 'Good afternoon';
  return 'Good evening';
}

const WELCOME_MODES = [
  { id: 'direct', label: 'Direct', icon: 'zap', color: '#007AFF', desc: 'Execute immediately' },
  { id: 'plan', label: 'Plan', icon: 'list', color: '#AF52DE', desc: 'Confirm a plan first' },
  { id: 'teacher', label: 'Teacher', icon: 'book', color: '#34C759', desc: 'Explain as I go' },
];

const WELCOME_SUGGESTIONS = {
  direct: [
    'Organize my Downloads folder',
    'Find screenshots from last week',
    'Rename photos by date taken',
    'Delete duplicate files in Desktop',
  ],
  plan: [
    'Reorganize my Projects folder',
    'Archive old files from 2023',
    'Consolidate my notes app exports',
  ],
  teacher: [
    'How do I search with regex?',
    'Explain what a tool call is',
    'Walk me through a safe rename',
  ],
};

function WelcomeView({ mode, setMode, onPick }) {
  const wvStyle = {
    wrap: { flex: 1, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center', padding: '18px 20px', gap: 16, overflow: 'hidden' },
    glow: { position: 'relative', width: 96, height: 96, display: 'grid', placeItems: 'center' },
    greeting: { font: 'var(--type-title-2)', color: 'var(--fg-1)', textAlign: 'center' },
    sub: { font: 'var(--type-subheadline)', color: 'var(--fg-2)', textAlign: 'center', marginTop: -8 },
    modes: { display: 'flex', gap: 6, background: 'rgba(0,0,0,0.04)', padding: 4, borderRadius: 10, border: '0.5px solid rgba(60,60,67,0.1)' },
    modeBtn: (active, c) => ({ display: 'flex', alignItems: 'center', gap: 6, padding: '6px 10px', borderRadius: 7, border: 'none', cursor: 'pointer',
      background: active ? '#fff' : 'transparent', color: active ? c : 'var(--fg-2)',
      boxShadow: active ? '0 1px 2px rgba(0,0,0,0.08)' : 'none', font: 'var(--type-caption)', fontWeight: 600 }),
    chips: { display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 6, width: '100%' },
    chip: { display: 'flex', alignItems: 'center', gap: 6, padding: '8px 10px', borderRadius: 8, background: 'rgba(0,122,255,0.06)', border: '0.5px solid rgba(0,122,255,0.15)', font: 'var(--type-caption)', color: 'var(--fg-1)', cursor: 'pointer', textAlign: 'left', lineHeight: 1.3 },
  };
  const current = WELCOME_MODES.find(m => m.id === mode);
  return (
    <div style={wvStyle.wrap}>
      <div style={wvStyle.glow}>
        <div style={{ position: 'absolute', inset: 0, borderRadius: '50%', background: `radial-gradient(circle, ${current.color}33 0%, transparent 70%)` }} />
        <div style={{ position: 'absolute', inset: 14, borderRadius: '50%', border: `1.5px solid ${current.color}`, opacity: 0.3 }} />
        <div style={{ position: 'absolute', inset: 26, borderRadius: '50%', border: `1.5px solid ${current.color}`, opacity: 0.5 }} />
        <Icon name="brain" size={36} color={current.color} strokeWidth={1.4} />
      </div>
      <div>
        <div style={wvStyle.greeting}>{greeting()}</div>
        <div style={wvStyle.sub}>How can I help with your files?</div>
      </div>
      <div style={wvStyle.modes}>
        {WELCOME_MODES.map(m => (
          <button key={m.id} style={wvStyle.modeBtn(mode === m.id, m.color)} onClick={() => setMode(m.id)}>
            <Icon name={m.icon} size={12} color={mode === m.id ? m.color : 'currentColor'} />
            {m.label}
          </button>
        ))}
      </div>
      <div style={wvStyle.chips}>
        {WELCOME_SUGGESTIONS[mode].map(s => (
          <button key={s} style={wvStyle.chip} onClick={() => onPick(s)}>
            <Icon name="sparkles" size={11} color={current.color} />
            <span>{s}</span>
          </button>
        ))}
      </div>
    </div>
  );
}

window.WelcomeView = WelcomeView;
