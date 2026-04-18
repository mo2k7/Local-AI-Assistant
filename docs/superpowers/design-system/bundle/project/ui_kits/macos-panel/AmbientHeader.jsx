/* global React, Icon */
const { useEffect, useState } = React;

function AmbientRing({ status = 'idle', size = 28 }) {
  const color = {
    idle: '#8E8E93', connecting: '#5AC8FA', thinking: '#007AFF',
    tool: '#AF52DE', streaming: '#34C759', error: '#FF3B30', complete: '#34C759',
  }[status] || '#8E8E93';
  const animating = status !== 'idle' && status !== 'complete';
  return (
    <div style={{ position: 'relative', width: size, height: size, display: 'grid', placeItems: 'center' }}>
      <div style={{ position: 'absolute', inset: 0, borderRadius: '50%', border: `1.5px solid ${color}`, opacity: 0.35, animation: animating ? 'pulse 1.6s ease-in-out infinite' : 'none' }} />
      <div style={{ position: 'absolute', inset: 4, borderRadius: '50%', border: `1.2px solid ${color}`, opacity: 0.55 }} />
      <Icon name="brain" size={size * 0.55} color={color} strokeWidth={1.6} />
      {status !== 'idle' && (
        <div style={{ position: 'absolute', right: -1, bottom: -1, width: 7, height: 7, borderRadius: '50%', background: color, border: '1.5px solid rgba(255,255,255,0.85)' }} />
      )}
    </div>
  );
}

function AmbientHeader({ title, status, onMenu, onNotes, onClear }) {
  const ahStyle = {
    row: { display: 'flex', alignItems: 'center', gap: 10, height: 48, padding: '0 14px', borderBottom: '0.5px solid rgba(60,60,67,0.12)', background: 'linear-gradient(180deg, rgba(255,255,255,0.4), rgba(255,255,255,0.15))' },
    meta: { display: 'flex', flexDirection: 'column', lineHeight: 1.15, minWidth: 0, flex: 1 },
    t1: { font: 'var(--type-headline)', color: 'var(--fg-1)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' },
    t2: { font: 'var(--type-caption-2)', color: 'var(--fg-2)' },
    btn: { width: 28, height: 28, borderRadius: '50%', border: 'none', background: 'transparent', color: 'var(--fg-2)', cursor: 'pointer', display: 'grid', placeItems: 'center' },
  };
  const statusLabel = { idle: 'Ready', connecting: 'Connecting…', thinking: 'Thinking…', tool: 'Running tool…', streaming: 'Streaming…', error: 'Error', complete: 'Ready' }[status];
  return (
    <div style={ahStyle.row}>
      <AmbientRing status={status} />
      <div style={ahStyle.meta}>
        <div style={ahStyle.t1}>{title}</div>
        <div style={ahStyle.t2}>{statusLabel}</div>
      </div>
      <button style={ahStyle.btn} onClick={onNotes} title="Notes"><Icon name="note" size={15} /></button>
      <button style={ahStyle.btn} onClick={onClear} title="Clear messages"><Icon name="trash" size={15} /></button>
      <button style={ahStyle.btn} onClick={onMenu} title="Menu"><Icon name="more" size={15} /></button>
    </div>
  );
}

window.AmbientHeader = AmbientHeader;
window.AmbientRing = AmbientRing;
