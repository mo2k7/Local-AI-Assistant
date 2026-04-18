/* global React, AmbientHeader, WelcomeView, MessageList, Composer, StatusBar */
const { useState, useRef, useEffect } = React;

function Panel() {
  const [mode, setMode] = useState('direct');
  const [messages, setMessages] = useState([]);
  const [status, setStatus] = useState('idle');
  const [menuOpen, setMenuOpen] = useState(false);
  const [title, setTitle] = useState('New Session');
  const scrollRef = useRef(null);

  useEffect(() => {
    if (scrollRef.current) scrollRef.current.scrollTop = scrollRef.current.scrollHeight;
  }, [messages, status]);

  const run = async (text) => {
    if (title === 'New Session') setTitle(text.length > 28 ? text.slice(0, 28) + '…' : text);
    setMessages(m => [...m, { type: 'user', text }]);
    setStatus('thinking');
    const t0 = performance.now();
    setMessages(m => [...m, { type: 'status', kind: 'thinking', elapsed: 0 }]);

    await new Promise(r => setTimeout(r, 900));
    setMessages(m => {
      const c = [...m]; c[c.length - 1] = { type: 'status', kind: 'thinking', elapsed: (performance.now() - t0) / 1000 };
      return c;
    });

    // Tool call
    await new Promise(r => setTimeout(r, 400));
    setStatus('tool');
    setMessages(m => m.slice(0, -1).concat([{ type: 'tool', name: 'search_files', args: { query: '*.png', scope: '~/Downloads' }, state: 'running' }]));
    await new Promise(r => setTimeout(r, 1100));
    setMessages(m => {
      const c = [...m]; const last = c[c.length - 1];
      c[c.length - 1] = { ...last, state: 'succeeded', elapsed: 1.1 };
      return c;
    });

    // Streaming
    setStatus('streaming');
    const full = "Found 24 screenshots. I'll group them by date taken and move each into a dated subfolder. Say the word and I'll start.";
    setMessages(m => [...m, { type: 'assistant', text: '', streaming: true }]);
    for (let i = 1; i <= full.length; i += 2) {
      await new Promise(r => setTimeout(r, 18));
      setMessages(m => {
        const c = [...m]; const last = c[c.length - 1];
        c[c.length - 1] = { ...last, text: full.slice(0, i) };
        return c;
      });
    }
    setMessages(m => {
      const c = [...m]; const last = c[c.length - 1];
      c[c.length - 1] = { ...last, streaming: false, text: full };
      return c;
    });
    setStatus('complete');
    setTimeout(() => setStatus('idle'), 600);
  };

  const clear = () => { setMessages([]); setTitle('New Session'); setStatus('idle'); };

  const panelStyle = {
    shell: { width: 400, height: 600, borderRadius: 20,
      background: 'rgba(246,246,248,0.72)',
      backdropFilter: 'blur(30px) saturate(180%)',
      WebkitBackdropFilter: 'blur(30px) saturate(180%)',
      border: '0.5px solid rgba(60,60,67,0.18)',
      boxShadow: '0 12px 40px rgba(0,0,0,0.25), 0 0 0 0.5px rgba(255,255,255,0.4) inset',
      display: 'flex', flexDirection: 'column', overflow: 'hidden', position: 'relative' },
    trafficLights: { position: 'absolute', top: 14, left: 14, display: 'flex', gap: 6, zIndex: 2 },
    dot: (c) => ({ width: 11, height: 11, borderRadius: '50%', background: c, opacity: 0.9 }),
    body: { flex: 1, display: 'flex', flexDirection: 'column', minHeight: 0, paddingTop: 0 },
    scroll: { flex: 1, overflowY: 'auto', minHeight: 0 },
    menu: { position: 'absolute', top: 48, right: 12, width: 220, padding: 4, borderRadius: 12,
      background: 'rgba(255,255,255,0.85)', backdropFilter: 'blur(22px) saturate(180%)',
      border: '0.5px solid rgba(60,60,67,0.18)', boxShadow: '0 9px 18px rgba(0,0,0,0.25)', zIndex: 3, font: 'var(--type-subheadline)' },
    menuItem: { display: 'flex', alignItems: 'center', gap: 10, padding: '7px 10px', borderRadius: 7, cursor: 'pointer', color: 'var(--fg-1)' },
    menuSep: { height: 1, background: 'rgba(60,60,67,0.12)', margin: '4px 2px' },
    menuHead: { font: 'var(--type-caption-2)', color: 'var(--fg-3)', padding: '6px 10px 2px', fontWeight: 600, textTransform: 'uppercase', letterSpacing: '0.4px' },
  };

  const menuItemHover = (e, on) => { e.currentTarget.style.background = on ? 'rgba(0,122,255,0.1)' : 'transparent'; };

  return (
    <div style={panelStyle.shell}>
      <div style={panelStyle.trafficLights}>
        <div style={panelStyle.dot('#FF5F57')}/>
        <div style={panelStyle.dot('#FEBC2E')}/>
        <div style={panelStyle.dot('#28C840')}/>
      </div>
      <div style={{ height: 14 }} />
      <AmbientHeader title={title} status={status}
        onMenu={() => setMenuOpen(o => !o)}
        onNotes={() => alert('Session notes')}
        onClear={clear} />

      {menuOpen && (
        <div style={panelStyle.menu} onMouseLeave={() => setMenuOpen(false)}>
          <div style={panelStyle.menuHead}>Session</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Rename Session</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Switch Session</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Manage Sessions</div>
          <div style={panelStyle.menuSep} />
          <div style={panelStyle.menuHead}>Agent</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Memory: Ephemeral</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Verbosity: Concise</div>
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Deep Think</div>
          <div style={panelStyle.menuSep} />
          <div style={panelStyle.menuItem} onMouseEnter={(e)=>menuItemHover(e,true)} onMouseLeave={(e)=>menuItemHover(e,false)}>Settings…</div>
        </div>
      )}

      <div style={panelStyle.body}>
        {messages.length === 0 ? (
          <WelcomeView mode={mode} setMode={setMode} onPick={run} />
        ) : (
          <div ref={scrollRef} style={panelStyle.scroll}>
            <MessageList messages={messages} />
          </div>
        )}
        <Composer onSend={run} />
        <StatusBar />
      </div>
    </div>
  );
}

window.Panel = Panel;
