# Command palette (variant b) — exact anatomy

Surface 03. Generated mechanically from `design/components/Palette.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see Palette.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes plIn{from{opacity:0;transform:translateY(-6px) scale(.985)}to{opacity:1;transform:none}} @keyframes plFade{from{opacity:0}to{opacity:1}} @keyframes plToast{0%{opacity:0;transform:translateY(4px)}12%,85%{opacity:1;transform:none}100%{opacity:0}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}">
  style: position:relative;width:420px;height:680px;pointer-events:none;font-family:var(--font-system);color:var(--fg-1);text-align:left
  <sc-if value="{{ open }}">
    <div onMouseDown="{{ close }}">
      style: position:absolute;inset:0;border-radius:20px;background:color-mix(in srgb,var(--panel-bg) 55%,transparent);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px);pointer-events:auto;animation:{{ fade }}
  <sc-if value="{{ toast.show }}">
    <div>
      style: position:absolute;left:0;right:0;bottom:118px;display:flex;justify-content:center
      <div>
        style: display:inline-flex;align-items:center;gap:7px;height:30px;padding:0 13px 0 10px;border-radius:999px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1 var(--font-system);white-space:nowrap;animation:{{ toast.anim }}
        <span>
          style: display:flex;color:var(--success)
          "{{ s.check }}"
        "{{ toast.text }}"
  <sc-if value="{{ open }}">
    <div>
      style: position:absolute;left:{{ g.l }};top:{{ g.t }};width:{{ g.w }};height:{{ g.h }};border-radius:12px;background:var(--input-bg);backdrop-filter:blur(24px) saturate(180%);-webkit-backdrop-filter:blur(24px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow),0 24px 48px rgba(0,0,0,.12);display:flex;flex-direction:column;overflow:hidden;pointer-events:auto;animation:{{ pop }}
      <div>
        style: display:flex;align-items:center;gap:8px;height:48px;padding:0 10px 0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
        <span>
          style: display:flex;color:var(--fg-2)
          "{{ l.search }}"
        <sc-if value="{{ crumb.show }}">
          <button onClick="{{ back }}" title="Back (Esc)">
            style: display:inline-flex;align-items:center;gap:4px;height:24px;padding:0 8px 0 6px;border-radius:7px;border:none;background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
            <span>
              style: display:flex;color:var(--fg-2)
              "{{ xs.chevLeft }}"
            "{{ crumb.text }}"
        <input ref="{{ inRef }}" value="{{ q }}" onChange="{{ onQ }}" onKeyDown="{{ onKey }}" placeholder="{{ placeholder }}" spellcheck="false">
          style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 15px/1.3 var(--font-system);color:var(--fg-1);padding:0;margin:0
        <span>
          style: font:500 11px/1 var(--font-mono);color:var(--fg-2);padding:4px 6px;border-radius:5px;border:0.5px solid var(--glass-stroke);flex:none
          "{{ escLabel }}"
      <div>
        style: flex:1;min-height:0;display:flex
        <div ref="{{ listRef }}">
          style: width:{{ g.lw }};flex:none;overflow-y:auto;padding:4px 6px 8px;box-sizing:border-box;border-right:{{ g.div }};transition:{{ g.tr }}
          <sc-for list="{{ rows }}" as="r" hint-placeholder-count="10">
            <div>
              style: display:flex;flex-direction:column
              <sc-if value="{{ r.isHead }}">
                <div>
                  style: display:flex;align-items:baseline;justify-content:space-between;gap:8px;padding:10px 8px 4px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);white-space:nowrap
                  <span>
                    style: overflow:hidden;text-overflow:ellipsis
                    "{{ r.label }}"
                  <span>
                    style: text-transform:none;letter-spacing:0;font-weight:500;font-size:10.5px;overflow:hidden;text-overflow:ellipsis
                    "{{ r.note }}"
              <sc-if value="{{ r.isItem }}">
                <div data-pi="{{ r.i }}" role="option" aria-selected="{{ r.on }}" onMouseMove="{{ r.hover }}" onClick="{{ r.run }}">
                  style: display:flex;align-items:center;gap:9px;min-height:{{ r.mh }};padding:4px 8px;border-radius:8px;background:{{ r.bg }};cursor:pointer;box-sizing:border-box
                  <span>
                    style: width:24px;height:24px;border-radius:6px;display:grid;place-items:center;flex:none;background:{{ r.tileBg }};color:{{ r.tileFg }}
                    "{{ r.iconEl }}"
                  <span>
                    style: display:flex;flex-direction:column;gap:2px;flex:1;min-width:0
                    <span>
                      style: font:500 13px/1.25 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                      "{{ r.title }}"
                    <sc-if value="{{ r.showSub }}">
                      <span>
                        style: font:400 11.5px/1.25 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                        "{{ r.sub }}"
                  <sc-if value="{{ r.hasCheck }}">
                    <span>
                      style: display:flex;color:var(--primary-blue);flex:none
                      "{{ s.check }}"
                  <sc-if value="{{ r.hasChip }}">
                    <span>
                      style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ r.chipBg }};color:{{ r.chipFg }};flex:none;white-space:nowrap
                      "{{ r.chip }}"
                  <sc-if value="{{ r.hasKbd }}">
                    <span>
                      style: font:500 11px/1 var(--font-mono);color:var(--fg-2);flex:none;white-space:nowrap
                      "{{ r.kbd }}"
                  <sc-if value="{{ r.hasDrill }}">
                    <span>
                      style: display:flex;color:var(--fg-3);flex:none
                      "{{ xs.chevRight }}"
      <div>
        style: display:flex;align-items:center;gap:12px;height:32px;padding:0 12px;flex:none;border-top:0.5px solid var(--glass-stroke);font:400 11px/1 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden
        <span>
          "↑↓ Navigate"
        <span>
          <b>
            style: font-weight:600;color:var(--fg-1)
            "⏎"
          "{{ verb }}"
        <sc-if value="{{ hasAlt }}">
          <span>
            <b>
              style: font-weight:600;color:var(--fg-1)
              "⌘⏎"
            "{{ altVerb }}"
        <span>
          style: flex:1
        <sc-if value="{{ isC }}">
          <button onClick="{{ togglePeek }}">
            style: height:22px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:{{ peekBg }};color:var(--fg-1);font:500 11px/1 var(--font-system);cursor:pointer;white-space:nowrap
            "→ Preview"
  <sc-if value="{{ pvShow }}">
    <div>
      style: position:absolute;left:{{ pg.l }};top:{{ pg.t }};width:{{ pg.w }};height:{{ pg.h }};max-height:{{ pg.mh }};border-radius:{{ pg.r }};background:{{ pg.bg }};border:{{ pg.bd }};box-shadow:{{ pg.sh }};backdrop-filter:{{ pg.bf }};-webkit-backdrop-filter:{{ pg.bf }};overflow-y:auto;overflow-x:hidden;pointer-events:auto;box-sizing:border-box;animation:{{ fade }}
      <div>
        style: padding:14px 14px 14px;display:flex;flex-direction:column;gap:12px;min-height:100%;box-sizing:border-box
        <div>
          style: display:flex;gap:10px;align-items:flex-start
          <span>
            style: width:32px;height:32px;border-radius:8px;display:grid;place-items:center;flex:none;background:{{ pv.tileBg }};color:{{ pv.tileFg }}
            "{{ pv.iconEl }}"
          <div>
            style: display:flex;flex-direction:column;gap:3px;min-width:0;padding-top:1px
            <div>
              style: font:600 14.5px/1.25 var(--font-system);letter-spacing:-0.1px;overflow-wrap:anywhere
              "{{ pv.title }}"
            <div>
              style: font:400 12px/1.35 var(--font-system);color:var(--fg-2);overflow-wrap:anywhere
              "{{ pv.sub }}"
        <sc-if value="{{ pv.hasChip }}">
          <div>
            style: display:flex
            <span>
              style: font:600 11px/1 var(--font-system);padding:4px 8px;border-radius:999px;background:{{ pv.chipBg }};color:{{ pv.chipFg }}
              "{{ pv.chip }}"
        <sc-if value="{{ pv.hasThumb }}">
          <div>
            style: height:112px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:repeating-linear-gradient(135deg,color-mix(in srgb,var(--fg-1) 4%,transparent) 0 8px,transparent 8px 16px);display:flex;align-items:flex-end;justify-content:flex-start;padding:8px;box-sizing:border-box
            <span>
              style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2);padding:3px 6px;border-radius:4px;background:var(--input-bg)
              "{{ pv.thumb }}"
        <sc-if value="{{ pv.hasQuote }}">
          <div>
            style: padding:9px 11px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 5%,transparent);font:400 13px/1.45 var(--font-system);text-wrap:pretty
            "{{ pv.quote }}"
        <sc-if value="{{ pv.hasDesc }}">
          <div>
            style: font:400 12.5px/1.5 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "{{ pv.desc }}"
        <sc-if value="{{ pv.hasOpts }}">
          <div>
            style: display:flex;flex-direction:column;gap:2px;border-radius:8px;border:0.5px solid var(--glass-stroke);padding:3px
            <sc-for list="{{ pv.opts }}" as="o">
              <div>
                style: display:flex;align-items:center;gap:8px;padding:6px 8px;border-radius:6px;background:{{ o.bg }};font:500 12.5px/1.2 var(--font-system)
                <span>
                  style: width:14px;display:flex;color:var(--primary-blue)
                  "{{ o.mark }}"
                <span>
                  style: flex:1
                  "{{ o.label }}"
                <span>
                  style: font:400 11px/1 var(--font-mono);color:var(--fg-2)
                  "{{ o.kbd }}"
        <sc-if value="{{ pv.hasFacts }}">
          <div>
            style: display:grid;grid-template-columns:minmax(72px,auto) minmax(0,1fr);gap:6px 12px;font:400 12px/1.4 var(--font-system)
            <sc-for list="{{ pv.facts }}" as="f">
              <span>
                style: color:var(--fg-2);white-space:nowrap
                "{{ f.k }}"
              <span>
                style: overflow-wrap:anywhere;font-family:{{ f.ff }};font-size:{{ f.fs }}
                "{{ f.v }}"
        <sc-if value="{{ pv.hasList }}">
          <div>
            style: display:flex;flex-direction:column;gap:2px
            <div>
              style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);padding-bottom:5px
              "{{ pv.listTitle }}"
            <sc-for list="{{ pv.list }}" as="x">
              <div>
                style: display:flex;align-items:center;gap:8px;padding:3px 0;font:400 12px/1.35 var(--font-system)
                <span>
                  style: display:flex;width:14px;justify-content:center;color:{{ x.tone }}
                  "{{ x.iconEl }}"
                <span>
                  style: flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                  "{{ x.text }}"
                <span>
                  style: font:400 11px/1 var(--font-mono);color:var(--fg-2)
                  "{{ x.meta }}"
        <sc-if value="{{ pv.hasMono }}">
          <div>
            style: font:400 11.5px/1.6 var(--font-mono);white-space:pre;overflow-x:auto;padding:8px 10px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke)
            "{{ pv.mono }}"
        <sc-if value="{{ pv.hasNote }}">
          <div>
            style: display:flex;gap:7px;align-items:flex-start;font:400 12px/1.45 var(--font-system);color:var(--fg-2)
            <span>
              style: display:flex;padding-top:2px;color:{{ pv.noteTone }}
              "{{ pv.noteIcon }}"
            <span>
              style: text-wrap:pretty
              "{{ pv.note }}"
        <div>
          style: flex:1
        <sc-if value="{{ pv.hasBtns }}">
          <div>
            style: display:flex;flex-wrap:wrap;gap:6px
            <sc-for list="{{ pv.btns }}" as="b">
              <button onClick="{{ b.run }}">
                style: height:28px;padding:0 11px;border-radius:7px;border:{{ b.bd }};background:{{ b.bg }};color:{{ b.fg }};font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;gap:7px
                "{{ b.label }}"
                <span>
                  style: font:500 10.5px/1 var(--font-mono);opacity:.7
                  "{{ b.kbd }}"
```
