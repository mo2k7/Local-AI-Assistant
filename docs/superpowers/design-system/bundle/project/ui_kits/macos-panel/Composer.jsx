/* global React, Icon */
const { useState, useRef, useEffect } = React;

function Composer({ onSend, placeholder = 'Ask me anything…', disabled }) {
  const [value, setValue] = useState('');
  const [focused, setFocused] = useState(false);
  const ref = useRef(null);

  useEffect(() => {
    if (!ref.current) return;
    ref.current.style.height = 'auto';
    ref.current.style.height = Math.min(ref.current.scrollHeight, 180) + 'px';
  }, [value]);

  const submit = () => {
    if (!value.trim() || disabled) return;
    onSend(value.trim());
    setValue('');
  };
  const onKey = (e) => {
    if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); submit(); }
  };

  const hasText = value.trim().length > 0;
  const composerStyle = {
    wrap: { padding: '8px 12px 10px', borderTop: '0.5px solid rgba(60,60,67,0.1)', background: 'linear-gradient(0deg, rgba(255,255,255,0.5), rgba(255,255,255,0.25))' },
    field: { display: 'flex', alignItems: 'flex-end', gap: 8, padding: focused ? 11 : 12, borderRadius: 12,
      background: 'rgba(255,255,255,0.82)',
      border: focused ? '2px solid rgba(0,122,255,0.52)' : '1px solid rgba(60,60,67,0.14)',
      transition: 'border 150ms ease' },
    clip: { width: 20, height: 20, display: 'grid', placeItems: 'center', color: 'var(--fg-2)', cursor: 'pointer', marginBottom: 2 },
    input: { flex: 1, border: 'none', outline: 'none', background: 'transparent', resize: 'none', font: 'var(--type-body)', fontSize: 14, color: 'var(--fg-1)', lineHeight: 1.4, maxHeight: 180 },
    send: { width: 30, height: 30, borderRadius: '50%', border: 'none', cursor: hasText ? 'pointer' : 'default',
      background: hasText ? '#007AFF' : 'rgba(0,0,0,0.06)',
      color: hasText ? '#fff' : 'var(--fg-3)',
      transform: hasText ? 'scale(1)' : 'scale(0.88)',
      transition: 'all 200ms cubic-bezier(0.34,1.56,0.64,1)', display: 'grid', placeItems: 'center' },
    hint: { display: 'flex', justifyContent: 'space-between', padding: '4px 4px 0', font: 'var(--type-caption-2)', color: 'var(--fg-3)' },
  };
  return (
    <div style={composerStyle.wrap}>
      <div style={composerStyle.field}>
        <div style={composerStyle.clip}><Icon name="paperclip" size={14} /></div>
        <textarea
          ref={ref} rows={1}
          style={composerStyle.input}
          value={value}
          placeholder={placeholder}
          onChange={(e) => setValue(e.target.value)}
          onKeyDown={onKey}
          onFocus={() => setFocused(true)}
          onBlur={() => setFocused(false)}
        />
        <button style={composerStyle.send} onClick={submit} disabled={!hasText || disabled}>
          <Icon name="send" size={13} color={hasText ? '#fff' : 'currentColor'} strokeWidth={2.2}/>
        </button>
      </div>
      <div style={composerStyle.hint}>
        <span>{value.length} chars</span>
        <span>⏎ Send · ⇧⏎ Newline</span>
      </div>
    </div>
  );
}

window.Composer = Composer;
