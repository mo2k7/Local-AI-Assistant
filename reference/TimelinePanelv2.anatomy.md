# Main panel (live log) + composer host — exact anatomy

Surface 01-02. Generated mechanically from `design/components/TimelinePanel v2.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see TimelinePanelv2.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes dcSpin{to{transform:rotate(360deg)}} @keyframes dcBreathe{0%,100%{opacity:.35;transform:scale(.85)}50%{opacity:1;transform:scale(1)}} @keyframes dcBlink{0%,49%{opacity:1}50%,100%{opacity:0}} @keyframes dcPulse{0%,100%{transform:scale(1);opacity:.35}50%{transform:scale(1.15);opacity:.7}} @keyframes dcHalo{0%{transform:scale(1);opacity:.55}100%{transform:scale(1.9);opacity:0}} @keyframes dcRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes dcPop{0%{transform:scale(.6);opacity:0}100%{transform:scale(1);opacity:1}} @keyframes dcTint{0%{background:color-mix(in srgb,var(--primary-blue) 18%,transparent)}100%{background:color-mix(in srgb,var(--primary-blue) 7%,transparent)}}
<div>
  style: width:420px;height:680px;border-radius:20px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 55%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;position:relative;font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <div>
    style: display:flex;align-items:center;gap:10px;height:52px;padding:0 10px 0 14px;flex:none;position:relative
    <div>
      style: display:flex;gap:8px;margin-right:4px
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FF5F57;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FEBC2E;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#28C840;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
    "{{ ringHeader }}"
    <div>
      style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
      <div>
        style: font:600 14px/1.2 var(--font-system);letter-spacing:-0.1px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis
        "{{ title }}"
      <div>
        style: display:flex;align-items:center;gap:6px;font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden
        <span>
          style: width:6px;height:6px;border-radius:50%;flex:none;background:{{ st.color }}
        <span>
          style: overflow:hidden;text-overflow:ellipsis
          "{{ st.label }}"
        <span>
          style: font-family:var(--font-mono);font-size:11px;font-variant-numeric:tabular-nums;flex:none
          "{{ st.timer }}"
    <button onClick="{{ togglePop }}" style-hover="background:color-mix(in srgb,var(--fg-1) 10%,transparent)">
      style: display:inline-flex;align-items:center;gap:5px;height:26px;padding:0 7px 0 8px;border-radius:999px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 5%,transparent);color:var(--fg-1);font:500 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
      <span>
        style: color:var(--primary-blue);display:flex
        "{{ s.folder }}"
      <span>
        style: max-width:84px;overflow:hidden;text-overflow:ellipsis
        "{{ ctxShort }}"
      <span>
        style: color:var(--fg-2);display:flex
        "{{ xs.chevDown }}"
    <button title="More (⌘K)" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
      style: width:28px;height:28px;border-radius:8px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
      "{{ l.more }}"
    <sc-if value="{{ popOpen }}">
      <div>
        style: position:absolute;top:48px;right:10px;width:292px;z-index:5;border-radius:12px;background:var(--input-bg);backdrop-filter:blur(22px) saturate(180%);-webkit-backdrop-filter:blur(22px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);padding:6px;display:flex;flex-direction:column;gap:2px;animation:dcRise 200ms var(--ease-smooth)
        <div>
          style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);padding:8px 8px 4px
          "Mode"
        <div>
          style: display:flex;align-items:center;gap:8px;padding:6px 8px;font:500 13px/1.2 var(--font-system)
          <span>
            style: color:var(--primary-blue);display:flex
            "{{ i.bolt }}"
          "Direct"
          <span>
            style: flex:1
          <span>
            style: font:500 11px/1 var(--font-mono);color:var(--fg-2)
            "⌘1 ⌘2 ⌘3"
        <div>
          style: height:0.5px;background:var(--glass-stroke);margin:4px 6px
        <div>
          style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);padding:8px 8px 4px
          "Context"
        <sc-if value="{{ hasCtx }}">
          <div style-hover="background:var(--hover-bg)">
            style: display:flex;align-items:center;gap:8px;padding:6px 8px;border-radius:7px
            <span>
              style: color:var(--primary-blue);display:flex
              "{{ i.folder }}"
            <div>
              style: display:flex;flex-direction:column;gap:2px;flex:1;min-width:0
              <span>
                style: font:500 13px/1.2 var(--font-system)
                "Downloads"
              <span>
                style: font:400 11px/1.2 var(--font-mono);color:var(--fg-2)
                "~/Downloads · 214 items · read and move"
            <span>
              style: color:var(--fg-2);display:flex
              "{{ s.x }}"
        <sc-if value="{{ noCtx }}">
          <div>
            style: padding:6px 8px;font:400 12.5px/1.3 var(--font-system);color:var(--fg-2)
            "Nothing attached. The agent can only see what you add or grant."
        <div style-hover="background:var(--hover-bg)">
          style: display:flex;align-items:center;gap:8px;padding:6px 8px;border-radius:7px;color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));font:500 13px/1.2 var(--font-system);cursor:pointer
          "{{ i.plus }}Add File or Folder…"
        <div>
          style: height:0.5px;background:var(--glass-stroke);margin:4px 6px
        <div>
          style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);padding:8px 8px 4px
          "Connection"
        <div>
          style: display:grid;grid-template-columns:76px 1fr;row-gap:6px;padding:4px 8px 8px;font:400 12px/1.3 var(--font-system)
          <span>
            style: color:var(--fg-2)
            "Agent host"
          <span>
            style: display:flex;align-items:center;gap:6px
            <span>
              style: width:6px;height:6px;border-radius:50%;background:{{ conn.color }}
            "{{ conn.label }} · local socket"
          <span>
            style: color:var(--fg-2)
            "Model"
          <span>
            "Gemini 2.5 Pro"
          <span>
            style: color:var(--fg-2)
            "Thinking"
          <span>
            "Standard"
  <div>
    style: height:0.5px;background:var(--glass-stroke);flex:none
  <div ref="{{ scrollRef }}" onScroll="{{ onScroll }}">
    style: flex:1;min-height:0;overflow-y:auto;position:relative
    <sc-if value="{{ isEmpty }}">
      <div>
        style: min-height:100%;display:flex;flex-direction:column;justify-content:center;padding:24px 22px 12px;gap:20px;box-sizing:border-box
        "{{ ringBig }}"
        <div>
          style: display:flex;flex-direction:column;gap:6px
          <div>
            style: font:600 22px/1.2 var(--font-system);letter-spacing:-0.3px
            "{{ greeting }}"
          <div>
            style: font:400 13.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "Ask in plain words. Anything risky stops and asks you first."
        <div>
          style: display:flex;flex-direction:column;gap:2px;margin:0 -8px
          <sc-for list="{{ suggestions }}" as="sg" hint-placeholder-count="4">
            <button onClick="{{ sg.on }}" style-hover="background:var(--hover-bg)">
              style: display:flex;align-items:center;gap:10px;padding:9px 10px;border-radius:10px;border:none;background:transparent;color:var(--fg-1);font:400 13.5px/1.3 var(--font-system);text-align:left;cursor:pointer
              <span>
                style: color:var(--fg-2);display:flex
                "{{ sg.iconEl }}"
              <span>
                style: flex:1
                "{{ sg.text }}"
              <span>
                style: color:var(--fg-3);display:flex
                "{{ s.chevRight }}"
        <div>
          style: display:flex;align-items:center;gap:8px;font:400 11.5px/1 var(--font-system);color:var(--fg-2)
          <span>
            style: font:500 11px/1 var(--font-mono);padding:4px 6px;border-radius:5px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke)
            "⌘K"
          "Every action, tool and setting"
    <sc-if value="{{ notEmpty }}">
      <div>
        style: display:flex;flex-direction:column;gap:14px;padding:16px 16px 20px
        <div>
          style: display:flex;flex-direction:column;align-items:flex-end;gap:5px;animation:{{ anim }}
          <div>
            style: max-width:84%;padding:9px 12px;border-radius:14px 14px 4px 14px;background:color-mix(in srgb,var(--primary-blue) 13%,var(--card-bg));border:0.5px solid color-mix(in srgb,var(--primary-blue) 18%,transparent);font:400 14px/1.45 var(--font-system);text-wrap:pretty
            "{{ userText }}"
          <div>
            style: display:flex;align-items:center;gap:6px;font:500 11px/1 var(--font-system);color:var(--fg-2)
            <sc-if value="{{ um.hasMode }}">
              <span>
                style: display:inline-flex;align-items:center;gap:4px;height:18px;padding:0 6px;border-radius:999px;background:{{ um.modeBg }};color:{{ um.modeFg }};font-weight:600
                "{{ um.modeIcon }}{{ um.mode }}"
            <sc-if value="{{ um.deep }}">
              <span>
                style: display:inline-flex;align-items:center;gap:4px;height:18px;padding:0 6px;border-radius:999px;background:color-mix(in srgb,var(--info) 12%,transparent);color:color-mix(in srgb,var(--info) 72%,var(--fg-1));font-weight:600
                "{{ um.deepIcon }}Deep Think"
            <sc-if value="{{ um.hasAtt }}">
              <span>
                style: display:inline-flex;align-items:center;gap:4px
                "{{ um.attIcon }}{{ um.att }}"
            <span>
              "{{ um.time }}"
        <div>
          style: display:flex;flex-direction:column
          <sc-for list="{{ items }}" as="it" hint-placeholder-count="4">
            <div>
              style: display:grid;grid-template-columns:22px minmax(0,1fr);column-gap:8px;animation:{{ anim }}
              <div>
                style: position:relative
                <div>
                  style: position:absolute;left:10.5px;width:0;top:{{ it.lt }};bottom:{{ it.lb }};border-left:1px {{ it.ls }} var(--glass-stroke)
                <div>
                  style: position:relative;margin:4px auto 0;width:22px;height:22px
                  "{{ it.halo }}"
                  <div>
                    style: position:absolute;inset:0;border-radius:50%;background:{{ it.nodeBg }};border:1px {{ it.ns }} {{ it.nodeStroke }};display:grid;place-items:center;color:{{ it.tone }};box-sizing:border-box
                    "{{ it.nodeEl }}"
              <div>
                style: padding:5px 0 {{ it.pb }};min-width:0;display:flex;flex-direction:column;gap:4px
                <sc-if value="{{ it.isTool }}">
                  <button onClick="{{ it.toggle }}" style-hover="background:var(--hover-bg)" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:0">
                    style: display:flex;align-items:baseline;gap:6px;border:none;background:transparent;padding:3px 6px;margin:0 -6px;border-radius:6px;cursor:pointer;text-align:left;color:var(--fg-1);font:400 13px/1.35 var(--font-system);min-width:0
                    <span>
                      style: font-weight:600;white-space:nowrap
                      "{{ it.verb }}"
                    <span>
                      style: flex:1;min-width:0;color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-family:{{ it.tFont }};font-size:{{ it.tSize }}
                      "{{ it.target }}"
                    <span>
                      style: font:400 11px/1 var(--font-mono);color:var(--fg-2);font-variant-numeric:tabular-nums;flex:none
                      "{{ it.dur }}"
                  <div>
                    style: font:400 11.5px/1.35 var(--font-system);color:{{ it.metaColor }}
                    "{{ it.meta }}"
                  <sc-if value="{{ it.hasLive }}">
                    <div>
                      style: display:flex;flex-direction:column;gap:6px;margin-top:2px
                      <sc-if value="{{ it.hasProg }}">
                        <div>
                          style: height:4px;border-radius:2px;background:color-mix(in srgb,var(--fg-1) 8%,transparent);overflow:hidden
                          <div>
                            style: height:100%;width:{{ it.pct }};border-radius:2px;background:var(--status-tool-call);transition:width 100ms linear
                      <sc-if value="{{ it.hasTerm }}">
                        <div>
                          style: font:400 11.5px/1.6 var(--font-mono);white-space:pre;overflow:hidden;padding:8px 10px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke)
                          <span>
                            style: color:var(--fg-2)
                            "{{ it.termCmd }}"
                          "{{ it.termText }}{{ it.cursor }}"
                  <sc-if value="{{ it.expanded }}">
                    <div>
                      style: margin-top:2px;border-radius:10px;background:var(--card-bg);border:0.5px solid var(--depth-surface-stroke);box-shadow:var(--depth-surface-shadow);padding:10px 12px;display:flex;flex-direction:column;gap:8px;animation:{{ anim }}
                      <sc-for list="{{ it.rows }}" as="r">
                        <div>
                          style: display:grid;grid-template-columns:64px minmax(0,1fr);gap:8px;font:400 12px/1.4 var(--font-system)
                          <span>
                            style: color:var(--fg-2)
                            "{{ r.k }}"
                          <span>
                            style: overflow-wrap:anywhere
                            "{{ r.v }}"
                      <sc-if value="{{ it.hasOut }}">
                        <div>
                          style: font:400 11.5px/1.55 var(--font-mono);white-space:pre;overflow-x:auto;padding:8px 10px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
                          "{{ it.out }}"
                      <div>
                        style: display:flex;align-items:center;justify-content:space-between;gap:8px;font:400 11px/1.3 var(--font-system);color:var(--fg-2)
                        <span>
                          "{{ it.foot }}"
                        <span>
                          style: color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));font-weight:500;cursor:pointer
                          "{{ it.action }}"
                <sc-if value="{{ it.isThink }}">
                  <button onClick="{{ it.toggle }}" style-hover="background:var(--hover-bg)">
                    style: display:flex;align-items:baseline;gap:6px;border:none;background:transparent;padding:3px 6px;margin:0 -6px;border-radius:6px;cursor:pointer;text-align:left;color:var(--fg-2);font:400 13px/1.35 var(--font-system)
                    <span>
                      "{{ it.label }}"
                    <span>
                      style: font:400 11px/1 var(--font-mono);font-variant-numeric:tabular-nums
                      "{{ it.timer }}"
                    <span>
                      style: display:flex;align-self:center
                      "{{ it.chev }}"
                  <sc-if value="{{ it.hasLive }}">
                    <div>
                      style: font:400 12px/1.4 var(--font-system);color:var(--fg-2)
                      "{{ it.liveText }}"
                  <sc-if value="{{ it.expanded }}">
                    <div>
                      style: display:flex;flex-direction:column;gap:4px;padding:8px 10px;border-radius:9px;background:color-mix(in srgb,var(--fg-1) 4%,transparent);border:0.5px solid var(--glass-stroke)
                      <div>
                        style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);padding-bottom:2px
                        "Plan"
                      <sc-for list="{{ it.rows }}" as="r">
                        <div>
                          style: display:grid;grid-template-columns:16px 1fr;gap:6px;font:400 12px/1.4 var(--font-system)
                          <span>
                            style: font-family:var(--font-mono);color:var(--fg-2)
                            "{{ r.k }}"
                          <span>
                            "{{ r.v }}"
                <sc-if value="{{ it.isText }}">
                  <div>
                    style: padding-top:2px;font:400 14px/1.5 var(--font-system);text-wrap:pretty
                    "{{ it.text }}{{ it.caret }}"
                <sc-if value="{{ it.isEvent }}">
                  <div>
                    style: padding:3px 0;font:500 12px/1.35 var(--font-system);color:var(--fg-2)
                    "{{ it.text }}"
                <sc-if value="{{ it.isGhost }}">
                  <div>
                    style: display:flex;align-items:center;gap:8px;padding:3px 6px;margin:0 -6px;border-radius:6px;font:400 13px/1.35 var(--font-system);color:{{ it.gColor }};text-decoration:{{ it.deco }};animation:{{ it.gAnim }}
                    <span>
                      style: flex:1;min-width:0
                      "{{ it.text }}"
                    <sc-if value="{{ it.hasTag }}">
                      <span>
                        style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ it.tagBg }};color:{{ it.tagFg }};text-decoration:none;flex:none
                        "{{ it.tag }}"
                <sc-if value="{{ it.isApprovalPending }}">
                  <div>
                    style: display:flex;align-items:baseline;gap:6px;padding:3px 0;font:600 13px/1.35 var(--font-system)
                    "Waiting for your approval"
                    <span>
                      style: flex:1
                    <span>
                      style: font:400 11px/1 var(--font-mono);color:var(--fg-2);font-variant-numeric:tabular-nums
                      "{{ waitText }}"
                  <div ref="{{ cardRef }}">
                    style: border-radius:12px;border:1px solid color-mix(in srgb,var(--warning) 55%,transparent);background:linear-gradient(color-mix(in srgb,var(--warning) 7%,transparent),color-mix(in srgb,var(--warning) 7%,transparent)),var(--card-bg);box-shadow:var(--depth-floating-shadow);padding:12px;display:flex;flex-direction:column;gap:9px;margin-top:2px
                    <div>
                      style: display:flex;align-items:center;gap:8px
                      <span>
                        style: font:600 15px/1.25 var(--font-system);letter-spacing:-0.1px
                        "Move 38 files to Archive"
                      <span>
                        style: flex:1
                      <span>
                        style: font:600 10.5px/1 var(--font-system);padding:4px 7px;border-radius:999px;background:color-mix(in srgb,var(--warning) 16%,transparent);color:color-mix(in srgb,var(--warning) 62%,var(--fg-1));white-space:nowrap
                        "Medium risk"
                    <div>
                      style: border-radius:8px;background:color-mix(in srgb,var(--fg-1) 5%,transparent);padding:7px 10px;font:400 11.5px/1.6 var(--font-mono);display:grid;grid-template-columns:38px minmax(0,1fr);column-gap:8px
                      <span>
                        style: color:var(--fg-2)
                        "from"
                      <span>
                        "~/Downloads"
                      <span>
                        style: color:var(--fg-2)
                        "to"
                      <span>
                        "~/Documents/Archive/2026-10"
                        <span>
                          style: color:var(--fg-2)
                          "(new)"
                      <span>
                        style: color:var(--fg-2)
                        "files"
                      <span>
                        "38 · 6.1 GB · 1 open in Keynote"
                    <div>
                      style: font:400 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
                      "Files leave Downloads. Nothing is deleted or overwritten, and the move can be undone from the receipt."
                    <div>
                      style: display:grid;grid-template-columns:1fr 1fr 1fr;gap:6px
                      <button onClick="{{ deny }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
                        style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:5px
                        "{{ s.x }}Deny"
                      <button onClick="{{ allow }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
                        style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:5px
                        "{{ s.check }}Allow Once"
                      <button onClick="{{ allowAlways }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
                        style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                        "Always Allow…"
                    <div>
                      style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2);text-align:center
                      "Esc = Deny · Return does nothing here"
                <sc-if value="{{ it.isApprovalDone }}">
                  <div>
                    style: display:flex;align-items:baseline;gap:6px;padding:3px 0;font:400 13px/1.35 var(--font-system)
                    <span>
                      style: font-weight:600
                      "{{ it.label }}"
                    <span>
                      style: color:var(--fg-2);flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap
                      "Move 38 files to Archive"
                    <span>
                      style: font:400 11px/1 var(--font-mono);color:var(--fg-2)
                      "{{ it.timer }}"
                <sc-if value="{{ it.isEndDone }}">
                  <div>
                    style: padding:3px 0;font:600 13px/1.35 var(--font-system)
                    "Finished in 13.8s"
                  <div>
                    style: border-radius:12px;border:0.5px solid var(--depth-surface-stroke);background:var(--card-bg);box-shadow:var(--depth-surface-shadow);padding:11px 12px 10px;display:flex;flex-direction:column;gap:9px
                    <div>
                      style: display:grid;grid-template-columns:84px minmax(0,1fr);row-gap:5px;column-gap:8px;font:400 12.5px/1.4 var(--font-system)
                      <span>
                        style: color:var(--fg-2)
                        "Done"
                      <span>
                        "38 files moved, 0 failed"
                      <span>
                        style: color:var(--fg-2)
                        "Evidence"
                      <span>
                        "Downloads 9.4 GB → 3.3 GB"
                      <span>
                        style: color:var(--fg-2)
                        "Not verified"
                      <span>
                        style: color:color-mix(in srgb,var(--warning) 62%,var(--fg-1))
                        "Q3-Board-Deck.key was open in Keynote, so its checksum wasn't compared."
                      <span>
                        style: color:var(--fg-2)
                        "Your time"
                      <span>
                        "{{ it.timer }} to approve"
                    <div>
                      style: display:flex;gap:6px
                      <button style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                        style: height:28px;padding:0 12px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;gap:6px
                        "{{ s.receipt }}Open Receipt"
                      <button style-hover="background:var(--hover-bg)">
                        style: height:28px;padding:0 12px;border-radius:7px;border:none;background:transparent;color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                        "Undo Move"
                <sc-if value="{{ it.isEndNote }}">
                  <div>
                    style: padding:3px 0;font:600 13px/1.35 var(--font-system)
                    "{{ it.label }}"
                  <div>
                    style: font:400 14px/1.5 var(--font-system);text-wrap:pretty
                    "{{ it.text }}"
                <sc-if value="{{ it.isEndErr }}">
                  <div>
                    style: padding:3px 0;font:600 13px/1.35 var(--font-system)
                    "Connection lost"
                  <div>
                    style: border-radius:12px;border:1px solid color-mix(in srgb,var(--danger) 45%,transparent);background:linear-gradient(color-mix(in srgb,var(--danger) 6%,transparent),color-mix(in srgb,var(--danger) 6%,transparent)),var(--card-bg);padding:11px 12px;display:flex;flex-direction:column;gap:9px
                    <div>
                      style: font:400 12.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
                      "{{ it.text }}"
                    <div>
                      style: display:flex;gap:6px
                      <button onClick="{{ reconnect }}" style-hover="filter:brightness(1.08)">
                        style: height:28px;padding:0 12px;border-radius:7px;border:none;background:var(--primary-blue);color:#fff;font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;gap:6px
                        "{{ s.refresh }}Reconnect and Retry"
                      <button style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                        style: height:28px;padding:0 12px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                        "Show Log"
  <div>
    style: flex:none;position:relative
    <sc-if value="{{ showPill }}">
      <div>
        style: position:absolute;left:0;right:0;top:-42px;display:flex;justify-content:center;pointer-events:none
        <button onClick="{{ jumpLive }}">
          style: pointer-events:auto;display:inline-flex;align-items:center;gap:7px;height:28px;padding:0 12px;border-radius:999px;border:1px solid {{ pill.stroke }};background:var(--input-bg);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;box-shadow:var(--depth-floating-shadow)
          <span>
            style: width:7px;height:7px;border-radius:50%;background:{{ pill.dot }}
          "{{ pill.text }}"
          <span>
            style: color:var(--fg-2);display:flex
            "{{ s.arrowDown }}"
    <dc-import name="Composer" agent-state="{{ agentState }}" ghost-text="{{ ghost }}" last-msg="{{ userText }}" on-send="{{ onComposerSend }}" on-correction="{{ onCorrection }}" on-stop="{{ stop }}" reduce-motion="{{ rmProp }}" hint-size="100%,104px">
```
