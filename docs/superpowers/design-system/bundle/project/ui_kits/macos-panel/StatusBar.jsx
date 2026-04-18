/* global React, Icon */

function StatusBar({ memory = 'Ephemeral', verbosity = 'Concise', model = 'gemini-2.5-flash', connected = true }) {
  const sbStyle = {
    row: { display: 'flex', alignItems: 'center', gap: 10, padding: '6px 14px', borderTop: '0.5px solid rgba(60,60,67,0.08)', background: 'rgba(246,246,248,0.6)', font: 'var(--type-caption-2)', color: 'var(--fg-2)' },
    sep: { opacity: 0.4 },
    item: { display: 'flex', alignItems: 'center', gap: 4, cursor: 'pointer' },
    dot: { width: 6, height: 6, borderRadius: '50%', background: connected ? '#34C759' : '#8E8E93' },
  };
  return (
    <div style={sbStyle.row}>
      <div style={sbStyle.dot} />
      <span style={sbStyle.item}><Icon name="memory" size={10} /> {memory}</span>
      <span style={sbStyle.sep}>·</span>
      <span style={sbStyle.item}>{verbosity}</span>
      <span style={{ marginLeft: 'auto', fontFamily: 'var(--font-mono)', fontSize: 10, color: 'var(--fg-3)' }}>{model}</span>
    </div>
  );
}

window.StatusBar = StatusBar;
