/* global React, Icon */

function UserBubble({ text }) {
  return (
    <div style={{ display: 'flex', justifyContent: 'flex-end', padding: '4px 14px' }}>
      <div style={{ maxWidth: '75%', padding: '8px 12px', borderRadius: 12, background: '#007AFF', color: '#fff', font: 'var(--type-body)', fontSize: 14, lineHeight: 1.35, boxShadow: '0 1px 2px rgba(0,0,0,0.1)' }}>
        {text}
      </div>
    </div>
  );
}

function AssistantBubble({ children, streaming }) {
  return (
    <div style={{ display: 'flex', padding: '4px 14px', gap: 8 }}>
      <div style={{ flex: 1, maxWidth: '85%' }}>
        <div style={{ padding: '8px 12px', borderRadius: 12, background: 'rgba(255,255,255,0.7)', border: '0.5px solid rgba(60,60,67,0.12)', backdropFilter: 'blur(18px) saturate(180%)', color: 'var(--fg-1)', font: 'var(--type-body)', fontSize: 14, lineHeight: 1.45 }}>
          {children}
          {streaming && <span style={{ display: 'inline-block', width: 7, height: 14, background: '#34C759', marginLeft: 2, verticalAlign: 'text-bottom', animation: 'blink 1s infinite' }} />}
        </div>
      </div>
    </div>
  );
}

function StatusPill({ kind = 'thinking', text, elapsed }) {
  const map = {
    thinking: { color: '#007AFF', label: 'Thinking' },
    tool: { color: '#AF52DE', label: 'Tool call' },
    streaming: { color: '#34C759', label: 'Streaming' },
    error: { color: '#FF3B30', label: 'Error' },
    complete: { color: '#34C759', label: 'Complete' },
  };
  const c = map[kind];
  return (
    <div style={{ padding: '4px 14px' }}>
      <div style={{ display: 'inline-flex', alignItems: 'center', gap: 6, padding: '3px 10px', borderRadius: 999,
        background: `${c.color}22`, border: `0.5px solid ${c.color}4D`, color: c.color,
        font: 'var(--type-caption-2)', fontWeight: 600 }}>
        <span style={{ display: 'inline-flex', gap: 2 }}>
          <span style={{ width: 4, height: 4, borderRadius: '50%', background: c.color, animation: 'dot 1.2s infinite' }} />
          <span style={{ width: 4, height: 4, borderRadius: '50%', background: c.color, animation: 'dot 1.2s infinite 0.2s' }} />
          <span style={{ width: 4, height: 4, borderRadius: '50%', background: c.color, animation: 'dot 1.2s infinite 0.4s' }} />
        </span>
        {text || c.label}
        {elapsed != null && <span style={{ fontFamily: 'var(--font-mono)', opacity: 0.75 }}>· {elapsed.toFixed(1)}s</span>}
      </div>
    </div>
  );
}

function ToolCallCard({ name, args, state = 'running', elapsed }) {
  const color = state === 'running' ? '#AF52DE' : state === 'error' ? '#FF3B30' : '#34C759';
  const label = state === 'running' ? 'Running' : state === 'error' ? 'Failed' : 'Succeeded';
  return (
    <div style={{ padding: '4px 14px' }}>
      <div style={{ padding: 10, borderRadius: 8, background: 'rgba(255,255,255,0.55)', border: `1px solid ${color}66`, boxShadow: '0 5px 10px rgba(0,0,0,0.08)' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <Icon name="wrench" size={13} color={color} />
          <span style={{ fontFamily: 'var(--font-mono)', fontSize: 12, color: 'var(--fg-1)' }}>{name}</span>
          <span style={{ marginLeft: 'auto', font: 'var(--type-caption-2)', fontWeight: 600, padding: '2px 7px', borderRadius: 999, background: `${color}22`, color }}>{label}</span>
          {elapsed != null && <span style={{ fontFamily: 'var(--font-mono)', fontSize: 10, color: 'var(--fg-3)' }}>{elapsed.toFixed(1)}s</span>}
        </div>
        {args && Object.keys(args).length > 0 && (
          <div style={{ marginTop: 6, paddingLeft: 21, fontFamily: 'var(--font-mono)', fontSize: 11, color: 'var(--fg-2)', lineHeight: 1.6 }}>
            {Object.entries(args).map(([k, v]) => (
              <div key={k}><span style={{ color: 'var(--fg-3)' }}>{k}:</span> <span style={{ color: 'var(--fg-1)' }}>"{v}"</span></div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

function MessageList({ messages }) {
  return (
    <div style={{ flex: 1, overflowY: 'auto', paddingTop: 8, paddingBottom: 12, display: 'flex', flexDirection: 'column', gap: 2 }}>
      {messages.map((m, i) => {
        if (m.type === 'user') return <UserBubble key={i} text={m.text} />;
        if (m.type === 'assistant') return <AssistantBubble key={i} streaming={m.streaming}>{m.text}</AssistantBubble>;
        if (m.type === 'status') return <StatusPill key={i} kind={m.kind} text={m.text} elapsed={m.elapsed} />;
        if (m.type === 'tool') return <ToolCallCard key={i} name={m.name} args={m.args} state={m.state} elapsed={m.elapsed} />;
        return null;
      })}
    </div>
  );
}

window.MessageList = MessageList;
window.UserBubble = UserBubble;
window.AssistantBubble = AssistantBubble;
window.StatusPill = StatusPill;
window.ToolCallCard = ToolCallCard;
