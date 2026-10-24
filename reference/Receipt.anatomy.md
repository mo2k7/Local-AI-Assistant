# Task receipt (variant b) — exact anatomy

Surface 10. Generated mechanically from `design/components/Receipt.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see Receipt.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes rcIn{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes rcSlide{from{opacity:0;transform:translateX(28px)}to{opacity:1;transform:none}} @keyframes rcFade{from{opacity:0}to{opacity:1}} @keyframes rcSpin{to{transform:rotate(360deg)}} input::placeholder{color:var(--fg-3)}
<div>
  style: position:relative;width:1100px;height:700px;font-family:var(--font-system);color:var(--fg-1);text-align:left
  <sc-if value="{{ isCard }}" hint-placeholder-val="{{ false }}">
    <div>
      style: position:absolute;top:24px;right:24px;width:360px;display:flex;flex-direction:column;gap:10px;animation:{{ slideAnim }}
      <div>
        style: border-radius:16px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-floating-shadow);padding:12px 12px 12px 14px;box-sizing:border-box;display:flex;flex-direction:column;gap:10px
        <div>
          style: display:flex;align-items:center;gap:7px
          <span>
            style: width:20px;height:20px;border-radius:5px;background:var(--primary-blue);color:#fff;display:grid;place-items:center
            "{{ i.brainS }}"
          <span>
            style: font:600 11.5px/1 var(--font-system);color:var(--fg-2)
            "AI Agent"
          <span>
            style: font:500 11.5px/1 var(--font-system);color:var(--fg-3)
            "now"
          <span>
            style: flex:1
          <button>
            style: width:20px;height:20px;border-radius:50%;border:none;background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
            "{{ i.xS }}"
        <div>
          style: display:flex;gap:10px;align-items:flex-start
          <span>
            style: width:30px;height:30px;border-radius:50%;background:{{ o.tint }};color:{{ o.tone }};display:grid;place-items:center;flex:none
            "{{ o.icon }}"
          <div>
            style: flex:1;min-width:0;display:flex;flex-direction:column;gap:5px
            <div>
              style: font:600 13.5px/1.25 var(--font-system)
              "Tidy Downloads ·"
              <span>
                style: color:{{ o.ink }}
                "{{ o.label }}"
            <div>
              style: font:500 12.5px/1.4 var(--font-system);color:var(--fg-2);text-wrap:pretty
              "{{ cardLine }}"
            <sc-if value="{{ showStrip }}">
              <div>
                style: display:flex;gap:3px;padding-top:2px
                <sc-for list="{{ strip }}" as="s" hint-placeholder-count="6">
                  <span>
                    style: flex:1;height:5px;border-radius:3px;background:{{ s.bg }}
        <sc-if value="{{ confirmOff }}">
          <div>
            style: display:flex;gap:8px
            <button onClick="{{ cardPrimary.on }}">
              style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap
              "{{ cardPrimary.icon }}{{ cardPrimary.label }}"
            <button onClick="{{ openWin }}">
              style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap
              "{{ i.win }}View Receipt"
        <sc-if value="{{ confirm }}">
          <div>
            style: display:flex;flex-direction:column;gap:8px;padding:10px 12px;border-radius:10px;background:color-mix(in srgb,var(--primary-blue) 8%,transparent);border:0.5px solid color-mix(in srgb,var(--primary-blue) 24%,transparent);animation:{{ inAnim }}
            <sc-if value="{{ busyOff }}">
              <div>
                style: font:600 12.5px/1.3 var(--font-system)
                "{{ confirmTitle }}"
              <div>
                style: font:500 11.5px/1.4 var(--font-system);color:var(--fg-2)
                "{{ confirmSub }}"
              <div>
                style: display:flex;gap:8px
                <button onClick="{{ cancelConfirm }}">
                  style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
                  "Cancel"
                <button onClick="{{ doUndo }}">
                  style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px
                  "{{ i.undo }}{{ confirmBtn }}"
            <sc-if value="{{ busy }}">
              <div>
                style: display:flex;align-items:center;gap:8px;font:500 12px/1.3 var(--font-system)
                "{{ spinner }}{{ busyText }}"
        <sc-if value="{{ hasFlash }}">
          <div>
            style: display:flex;align-items:center;gap:6px;font:500 11.5px/1.3 var(--font-system);color:var(--fg-2);animation:{{ inAnim }}
            "{{ i.okS }}{{ flash }}"
      <div>
        style: font:500 11.5px/1.4 var(--font-system);color:var(--fg-2);padding:0 6px
        "{{ cardCaption }}"
  <sc-if value="{{ notCard }}" hint-placeholder-val="{{ true }}">
    <div>
      style: position:absolute;left:{{ sh.l }};top:{{ sh.t }};width:{{ sh.w }};height:{{ sh.h }};border-radius:{{ sh.r }};background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;box-sizing:border-box;animation:{{ fadeAnim }}
      <sc-if value="{{ isWin }}">
        <div>
          style: display:flex;align-items:center;gap:14px;height:52px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
          <div>
            style: display:flex;gap:8px;flex:none
            <span>
              style: width:12px;height:12px;border-radius:50%;background:#FF5F57
            <span>
              style: width:12px;height:12px;border-radius:50%;background:#FEBC2E
            <span>
              style: width:12px;height:12px;border-radius:50%;background:#28C840
          <span>
            style: font:600 14px/1 var(--font-system);margin-left:8px
            "Task History"
          <span>
            style: flex:1
          <div>
            style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 7%,transparent)
            <span>
              style: height:24px;padding:0 11px;border-radius:6px;display:flex;align-items:center;font:600 12px/1 var(--font-system);color:var(--fg-2)
              "Timeline"
            <span>
              style: height:24px;padding:0 11px;border-radius:6px;display:flex;align-items:center;font:600 12px/1 var(--font-system);color:var(--fg-2)
              "Terminal"
            <span>
              style: height:24px;padding:0 11px;border-radius:6px;display:flex;align-items:center;font:600 12px/1 var(--font-system);color:var(--fg-1);background:var(--input-bg);box-shadow:0 1px 2px rgba(0,0,0,.12)
              "Receipt"
      <sc-if value="{{ isPanel }}">
        <div>
          style: display:flex;align-items:center;gap:9px;height:48px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
          <span>
            style: width:26px;height:26px;border-radius:8px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);display:grid;place-items:center
            "{{ i.brain }}"
          <span>
            style: font:600 14px/1 var(--font-system)
            "AI Agent"
          <span>
            style: display:flex;align-items:center;gap:5px;height:20px;padding:0 8px;border-radius:10px;background:{{ o.tint }};color:{{ o.ink }};font:600 11px/1 var(--font-system)
            <span>
              style: width:6px;height:6px;border-radius:50%;background:{{ o.tone }}
            "{{ o.label }}"
          <span>
            style: flex:1
          <span>
            style: height:20px;padding:0 8px;border-radius:10px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);font:600 11px/20px var(--font-system)
            "Plan"
      <div>
        style: flex:1;min-height:0;display:flex
        <sc-if value="{{ isWin }}">
          <div>
            style: width:250px;flex:none;border-right:0.5px solid var(--glass-stroke);display:flex;flex-direction:column;min-height:0
            <div>
              style: padding:12px 12px 6px
              <div>
                style: display:flex;align-items:center;gap:7px;height:28px;padding:0 9px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-2)
                "{{ i.search }}"
                <input placeholder="Search Tasks">
                  style: flex:1;min-width:0;border:none;background:transparent;outline:none;font:500 12.5px/1 var(--font-system);color:var(--fg-1)
            <div>
              style: flex:1;min-height:0;overflow-y:auto;padding:4px 8px 12px;display:flex;flex-direction:column;gap:10px
              <sc-for list="{{ hist }}" as="hg" hint-placeholder-count="3">
                <div>
                  style: display:flex;flex-direction:column;gap:2px
                  <div>
                    style: font:600 11px/1 var(--font-system);color:var(--fg-2);padding:8px 8px 6px
                    "{{ hg.g }}"
                  <sc-for list="{{ hg.items }}" as="it">
                    <div>
                      style: display:flex;align-items:center;gap:9px;padding:7px 8px;border-radius:7px;background:{{ it.bg }}
                      <span>
                        style: display:flex;color:{{ it.tone }}
                        "{{ it.icon }}"
                      <div>
                        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                        <span>
                          style: font:600 12.5px/1.2 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                          "{{ it.title }}"
                        <span>
                          style: font:500 11px/1.2 var(--font-system);color:var(--fg-2)
                          "{{ it.meta }}"
        <div>
          style: flex:1;min-width:0;overflow-y:auto;padding:{{ colPad }};display:flex;flex-direction:column;gap:12px
          <sc-if value="{{ isPanel }}">
            <div>
              style: align-self:flex-end;max-width:300px;padding:8px 11px;border-radius:12px;background:color-mix(in srgb,var(--primary-blue) 12%,transparent);font:500 12.5px/1.4 var(--font-system)
              "Tidy my Downloads: invoices, screenshots, class files and photos into their folders. Trash old installers."
            <div>
              style: display:flex;align-items:center;gap:8px;padding:0 4px;font:500 12px/1.3 var(--font-system);color:var(--fg-2)
              <span>
                style: width:8px;height:8px;border-radius:50%;background:{{ lastNode.tone }};flex:none
              <span>
                style: flex:1;min-width:0
                "{{ lastNode.text }}"
              <span>
                style: font:500 11px/1 var(--font-mono);color:var(--fg-3)
                "{{ lastNode.t }}"
          <div>
            style: display:flex;flex-direction:column;background:{{ rc.bg }};border:{{ rc.bd }};border-radius:12px;box-shadow:{{ rc.sh }};overflow:{{ rc.ov }};flex:none
            <div>
              style: display:flex;align-items:center;gap:10px;padding:{{ rc.bandPad }};background:{{ o.band }};border-radius:{{ rc.bandR }}
              <span>
                style: width:{{ rc.iconBox }};height:{{ rc.iconBox }};border-radius:50%;background:{{ o.tint }};color:{{ o.tone }};display:grid;place-items:center;flex:none
                "{{ o.icon }}"
              <div>
                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:4px
                <span>
                  style: font:700 10.5px/1 var(--font-system);letter-spacing:.5px;color:{{ o.ink }}
                  "{{ o.caps }}"
                <span>
                  style: font-weight:600;font-size:{{ rc.tsz }};line-height:1.15;letter-spacing:-0.2px
                  "Tidy Downloads"
              <span>
                style: font:500 11.5px/1.3 var(--font-mono);color:var(--fg-2);white-space:nowrap
                "{{ whenLine }}"
              <sc-if value="{{ isPanel }}">
                <button onClick="{{ openWin }}" title="Open in Window">
                  style: width:26px;height:26px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                  "{{ i.win }}"
            <div>
              style: display:flex;flex-direction:column;gap:12px;padding:{{ rc.inPad }}
              <sc-if value="{{ showSentence }}">
                <p>
                  style: margin:0;font-weight:500;font-size:{{ rc.sentSz }};line-height:1.45;text-wrap:pretty
                  "{{ sentence }}"
              <sc-if value="{{ showStats }}">
                <div>
                  style: display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px
                  <sc-for list="{{ stats }}" as="st" hint-placeholder-count="4">
                    <button onClick="{{ st.on }}">
                      style: display:flex;flex-direction:column;align-items:flex-start;gap:4px;padding:8px 10px;border-radius:9px;background:{{ st.bg }};border:0.5px solid {{ st.bd }};color:var(--fg-1);cursor:{{ st.cur }};text-align:left;font-family:var(--font-system);min-width:0
                      <span>
                        style: font:600 16px/1.1 var(--font-system);font-variant-numeric:tabular-nums;white-space:nowrap
                        "{{ st.v }}"
                      <span>
                        style: font:500 11px/1 var(--font-system);color:{{ st.kfg }}
                        "{{ st.k }}"
              <sc-if value="{{ showStrip }}">
                <div>
                  style: display:flex;flex-direction:column;gap:7px
                  <div>
                    style: display:flex;gap:3px
                    <sc-for list="{{ strip }}" as="s" hint-placeholder-count="6">
                      <span onClick="{{ s.on }}" title="{{ s.tip }}">
                        style: flex:1;height:6px;border-radius:3px;background:{{ s.bg }};cursor:{{ s.cur }};outline:{{ s.ol }};outline-offset:2px
                  <div>
                    style: display:flex;justify-content:space-between;gap:10px;font:500 11.5px/1.3 var(--font-system);color:var(--fg-2)
                    <span>
                      "{{ stripLine }}"
                    <span>
                      style: font-family:var(--font-mono)
                      "{{ T }}"
              <sc-for list="{{ probs }}" as="p" hint-placeholder-count="0">
                <div>
                  style: display:flex;gap:9px;padding:9px 11px;border-radius:9px;background:{{ p.bg }}
                  <span>
                    style: display:flex;color:{{ p.tone }};padding-top:1px
                    "{{ p.icon }}"
                  <div>
                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                    <span>
                      style: font:600 12.5px/1.3 var(--font-system)
                      "{{ p.title }}"
                    <span>
                      style: font:500 12px/1.4 var(--font-system);color:var(--fg-2);text-wrap:pretty
                      "{{ p.text }}"
              <sc-if value="{{ isPanel }}">
                <button onClick="{{ toggleExp }}">
                  style: display:flex;align-items:center;gap:6px;height:24px;border:none;background:transparent;padding:0;color:var(--primary-blue);font:600 12px/1 var(--font-system);cursor:pointer;align-self:flex-start
                  "{{ expChev }}{{ expLabel }}"
              <sc-if value="{{ showBody }}">
                <div>
                  style: display:flex;flex-direction:column;gap:14px;animation:{{ inAnim }}
                  <sc-if value="{{ isD }}">
                    <div>
                      style: display:flex;align-items:center;gap:8px;flex-wrap:wrap
                      <div>
                        style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 7%,transparent)
                        <sc-for list="{{ viewSeg }}" as="t" hint-placeholder-count="2">
                          <button onClick="{{ t.on }}">
                            style: height:24px;padding:0 10px;border-radius:6px;border:none;background:{{ t.bg }};box-shadow:{{ t.sh }};color:{{ t.fg }};font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                            "{{ t.label }}"
                      <span>
                        style: flex:1
                      <sc-if value="{{ hasFocus }}">
                        <span>
                          style: font:500 11.5px/1 var(--font-system);color:var(--fg-2)
                          "{{ focusLabel }}"
                        <button onClick="{{ clearFocus }}">
                          style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--primary-blue);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                          "Show All"
                  <sc-if value="{{ showKind }}">
                    <div>
                      style: display:{{ secs.changes.disp }};flex-direction:column;gap:8px
                      <button onClick="{{ secs.changes.toggle }}">
                        style: display:flex;align-items:center;gap:7px;height:24px;border:none;background:transparent;padding:0;color:var(--fg-1);cursor:pointer;font:600 13px/1 var(--font-system)
                        <span>
                          style: display:flex;color:var(--fg-2)
                          "{{ secs.changes.chev }}"
                        "Changes"
                        <span>
                          style: font:500 12px/1 var(--font-system);color:var(--fg-2)
                          "{{ secs.changes.count }}"
                      <sc-if value="{{ secs.changes.open }}">
                        <div>
                          style: display:flex;flex-direction:column;gap:8px
                          <sc-for list="{{ groups }}" as="g" hint-placeholder-count="3">
                            <div>
                              style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                              <div>
                                style: display:flex;align-items:center;gap:10px;padding:8px 10px
                                <span>
                                  style: display:flex;color:var(--primary-blue)
                                  "{{ g.icon }}"
                                <div>
                                  style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                                  <span>
                                    style: font:600 12.5px/1.2 var(--font-system)
                                    "{{ g.label }}"
                                  <span>
                                    style: font:500 11px/1.2 var(--font-mono);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                    "{{ g.path }}"
                                <span>
                                  style: font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);text-align:right
                                  "{{ g.meta }}"
                                <sc-if value="{{ g.canUndo }}">
                                  <button onClick="{{ g.undo }}">
                                    style: height:24px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap;flex:none
                                    "{{ i.undoS }}{{ g.undoLabel }}"
                              <sc-for list="{{ g.shown }}" as="f">
                                <div>
                                  style: display:flex;align-items:center;gap:10px;padding:6px 10px 6px 34px;border-top:0.5px solid var(--depth-surface-stroke);min-height:34px;box-sizing:border-box
                                  <div>
                                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
                                    <span>
                                      style: font:500 12px/1.25 var(--font-system);color:{{ f.fg }};white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                      "{{ f.name }}"
                                    <sc-if value="{{ f.hasNote }}">
                                      <span>
                                        style: display:flex;align-items:center;gap:5px;font:500 11px/1.25 var(--font-system);color:{{ f.noteFg }}
                                        "{{ f.noteIcon }}{{ f.note }}"
                                  <sc-if value="{{ f.hasBtn }}">
                                    <button onClick="{{ f.undo }}">
                                      style: height:22px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 11px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
                                      "{{ f.btn }}"
                              <sc-if value="{{ g.hasMore }}">
                                <button onClick="{{ g.toggleMore }}">
                                  style: height:28px;border:none;border-top:0.5px solid var(--depth-surface-stroke);background:transparent;color:var(--primary-blue);font:600 11.5px/1 var(--font-system);cursor:pointer;text-align:left;padding:0 10px 0 34px
                                  "{{ g.moreLabel }}"
                    <div>
                      style: display:{{ secs.commands.disp }};flex-direction:column;gap:8px
                      <button onClick="{{ secs.commands.toggle }}">
                        style: display:flex;align-items:center;gap:7px;height:24px;border:none;background:transparent;padding:0;color:var(--fg-1);cursor:pointer;font:600 13px/1 var(--font-system)
                        <span>
                          style: display:flex;color:var(--fg-2)
                          "{{ secs.commands.chev }}"
                        "Commands"
                        <span>
                          style: font:500 12px/1 var(--font-system);color:var(--fg-2)
                          "{{ secs.commands.count }}"
                      <sc-if value="{{ secs.commands.open }}">
                        <div>
                          style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                          <sc-for list="{{ cmds }}" as="c" hint-placeholder-count="3">
                            <div>
                              style: display:flex;align-items:flex-start;gap:10px;padding:8px 10px;border-top:{{ c.bt }}
                              <span>
                                style: display:flex;color:var(--fg-2);padding-top:1px
                                "{{ i.term }}"
                              <div>
                                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:5px
                                <span>
                                  style: font:500 11.5px/1.4 var(--font-mono);overflow-wrap:anywhere
                                  "{{ c.c }}"
                                <span>
                                  style: display:flex;align-items:center;gap:6px;font:500 11px/1 var(--font-system);color:{{ c.ink }}
                                  <span>
                                    style: width:6px;height:6px;border-radius:50%;background:{{ c.tone }}
                                  "{{ c.m }}"
                        <a href="06 Terminal Panel.dc.html#1b">
                          style: display:flex;align-items:center;gap:4px;font:600 11.5px/1 var(--font-system);color:var(--primary-blue);text-decoration:none;align-self:flex-start
                          "Open in Terminal Tab{{ i.ext }}"
                    <div>
                      style: display:{{ secs.approvals.disp }};flex-direction:column;gap:8px
                      <button onClick="{{ secs.approvals.toggle }}">
                        style: display:flex;align-items:center;gap:7px;height:24px;border:none;background:transparent;padding:0;color:var(--fg-1);cursor:pointer;font:600 13px/1 var(--font-system)
                        <span>
                          style: display:flex;color:var(--fg-2)
                          "{{ secs.approvals.chev }}"
                        "Approvals"
                        <span>
                          style: font:500 12px/1 var(--font-system);color:var(--fg-2)
                          "{{ secs.approvals.count }}"
                      <sc-if value="{{ secs.approvals.open }}">
                        <div>
                          style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                          <sc-for list="{{ apprs }}" as="a" hint-placeholder-count="2">
                            <div>
                              style: display:flex;align-items:center;gap:8px 10px;padding:8px 10px;border-top:{{ a.bt }};flex-wrap:wrap
                              <span>
                                style: display:flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:10px;background:{{ a.riskBg }};color:{{ a.riskInk }};font:700 10px/1 var(--font-system);letter-spacing:.4px
                                "{{ i.shieldS }}{{ a.risk }}"
                              <span>
                                style: flex:1;min-width:150px;font:500 12px/1.3 var(--font-system)
                                "{{ a.what }}"
                              <span>
                                style: display:flex;align-items:center;gap:5px;font:600 11.5px/1 var(--font-system);color:{{ a.ink }};white-space:nowrap
                                "{{ a.icon }}{{ a.res }} · {{ a.time }}"
                    <sc-if value="{{ hasCreated }}">
                      <div>
                        style: display:{{ secs.created.disp }};flex-direction:column;gap:8px
                        <button onClick="{{ secs.created.toggle }}">
                          style: display:flex;align-items:center;gap:7px;height:24px;border:none;background:transparent;padding:0;color:var(--fg-1);cursor:pointer;font:600 13px/1 var(--font-system)
                          <span>
                            style: display:flex;color:var(--fg-2)
                            "{{ secs.created.chev }}"
                          "Created"
                          <span>
                            style: font:500 12px/1 var(--font-system);color:var(--fg-2)
                            "{{ secs.created.count }}"
                        <sc-if value="{{ secs.created.open }}">
                          <sc-for list="{{ created }}" as="n" hint-placeholder-count="1">
                            <div>
                              style: display:flex;align-items:center;gap:10px;padding:8px 10px;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;background:var(--input-bg)
                              <span>
                                style: display:flex;color:var(--warning)
                                "{{ i.note }}"
                              <div>
                                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                                <span>
                                  style: font:600 12.5px/1.2 var(--font-system)
                                  "{{ n.name }}"
                                <span>
                                  style: font:500 11px/1.2 var(--font-system);color:var(--fg-2)
                                  "{{ n.where }} · {{ n.note }}"
                              <a href="08 Notes Panel.dc.html#1b">
                                style: font:600 11.5px/1 var(--font-system);color:var(--primary-blue);text-decoration:none;white-space:nowrap
                                "Open"
                    <div>
                      style: display:{{ secs.usage.disp }};flex-direction:column;gap:8px
                      <button onClick="{{ secs.usage.toggle }}">
                        style: display:flex;align-items:center;gap:7px;height:24px;border:none;background:transparent;padding:0;color:var(--fg-1);cursor:pointer;font:600 13px/1 var(--font-system)
                        <span>
                          style: display:flex;color:var(--fg-2)
                          "{{ secs.usage.chev }}"
                        "Usage"
                      <sc-if value="{{ secs.usage.open }}">
                        <div>
                          style: display:grid;grid-template-columns:auto minmax(0,1fr);gap:7px 18px;padding:10px 12px;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;background:var(--input-bg);font:500 12px/1.3 var(--font-system)
                          <sc-for list="{{ usage }}" as="u" hint-placeholder-count="6">
                            <span>
                              style: color:var(--fg-2)
                              "{{ u.k }}"
                            <span>
                              style: font-variant-numeric:tabular-nums
                              "{{ u.v }}"
                  <sc-if value="{{ isB }}">
                    <div>
                      style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 7%,transparent);overflow-x:auto
                      <sc-for list="{{ tabs }}" as="t" hint-placeholder-count="5">
                        <button onClick="{{ t.on }}">
                          style: flex:1 0 auto;height:26px;padding:0 9px;border-radius:6px;border:none;background:{{ t.bg }};box-shadow:{{ t.sh }};color:{{ t.fg }};font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:5px
                          "{{ t.label }}"
                          <span>
                            style: font-weight:500;color:var(--fg-2)
                            "{{ t.n }}"
                    <div>
                      style: display:flex;flex-direction:column;gap:8px;animation:{{ tabAnim }}
                      <sc-if value="{{ tabIs.changes }}">
                        <sc-for list="{{ groups }}" as="g" hint-placeholder-count="3">
                          <div>
                            style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                            <div>
                              style: display:flex;align-items:center;gap:10px;padding:8px 10px
                              <span>
                                style: display:flex;color:var(--primary-blue)
                                "{{ g.icon }}"
                              <div>
                                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                                <span>
                                  style: font:600 12.5px/1.2 var(--font-system)
                                  "{{ g.label }}"
                                <span>
                                  style: font:500 11px/1.2 var(--font-mono);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                  "{{ g.path }}"
                              <span>
                                style: font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);text-align:right
                                "{{ g.meta }}"
                              <sc-if value="{{ g.canUndo }}">
                                <button onClick="{{ g.undo }}">
                                  style: height:24px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap;flex:none
                                  "{{ i.undoS }}{{ g.undoLabel }}"
                            <sc-for list="{{ g.shown }}" as="f">
                              <div>
                                style: display:flex;align-items:center;gap:10px;padding:6px 10px 6px 34px;border-top:0.5px solid var(--depth-surface-stroke);min-height:34px;box-sizing:border-box
                                <div>
                                  style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
                                  <span>
                                    style: font:500 12px/1.25 var(--font-system);color:{{ f.fg }};white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                    "{{ f.name }}"
                                  <sc-if value="{{ f.hasNote }}">
                                    <span>
                                      style: display:flex;align-items:center;gap:5px;font:500 11px/1.25 var(--font-system);color:{{ f.noteFg }}
                                      "{{ f.noteIcon }}{{ f.note }}"
                                <sc-if value="{{ f.hasBtn }}">
                                  <button onClick="{{ f.undo }}">
                                    style: height:22px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 11px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
                                    "{{ f.btn }}"
                            <sc-if value="{{ g.hasMore }}">
                              <button onClick="{{ g.toggleMore }}">
                                style: height:28px;border:none;border-top:0.5px solid var(--depth-surface-stroke);background:transparent;color:var(--primary-blue);font:600 11.5px/1 var(--font-system);cursor:pointer;text-align:left;padding:0 10px 0 34px
                                "{{ g.moreLabel }}"
                      <sc-if value="{{ tabIs.commands }}">
                        <div>
                          style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                          <sc-for list="{{ cmds }}" as="c" hint-placeholder-count="3">
                            <div>
                              style: display:flex;align-items:flex-start;gap:10px;padding:8px 10px;border-top:{{ c.bt }}
                              <span>
                                style: display:flex;color:var(--fg-2);padding-top:1px
                                "{{ i.term }}"
                              <div>
                                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:5px
                                <span>
                                  style: font:500 11.5px/1.4 var(--font-mono);overflow-wrap:anywhere
                                  "{{ c.c }}"
                                <span>
                                  style: display:flex;align-items:center;gap:6px;font:500 11px/1 var(--font-system);color:{{ c.ink }}
                                  <span>
                                    style: width:6px;height:6px;border-radius:50%;background:{{ c.tone }}
                                  "{{ c.m }}"
                        <a href="06 Terminal Panel.dc.html#1b">
                          style: display:flex;align-items:center;gap:4px;font:600 11.5px/1 var(--font-system);color:var(--primary-blue);text-decoration:none;align-self:flex-start
                          "Open in Terminal Tab{{ i.ext }}"
                      <sc-if value="{{ tabIs.approvals }}">
                        <div>
                          style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                          <sc-for list="{{ apprs }}" as="a" hint-placeholder-count="2">
                            <div>
                              style: display:flex;align-items:center;gap:8px 10px;padding:8px 10px;border-top:{{ a.bt }};flex-wrap:wrap
                              <span>
                                style: display:flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:10px;background:{{ a.riskBg }};color:{{ a.riskInk }};font:700 10px/1 var(--font-system);letter-spacing:.4px
                                "{{ i.shieldS }}{{ a.risk }}"
                              <span>
                                style: flex:1;min-width:150px;font:500 12px/1.3 var(--font-system)
                                "{{ a.what }}"
                              <span>
                                style: display:flex;align-items:center;gap:5px;font:600 11.5px/1 var(--font-system);color:{{ a.ink }};white-space:nowrap
                                "{{ a.icon }}{{ a.res }} · {{ a.time }}"
                      <sc-if value="{{ tabIs.created }}">
                        <sc-for list="{{ created }}" as="n" hint-placeholder-count="1">
                          <div>
                            style: display:flex;align-items:center;gap:10px;padding:8px 10px;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;background:var(--input-bg)
                            <span>
                              style: display:flex;color:var(--warning)
                              "{{ i.note }}"
                            <div>
                              style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                              <span>
                                style: font:600 12.5px/1.2 var(--font-system)
                                "{{ n.name }}"
                              <span>
                                style: font:500 11px/1.2 var(--font-system);color:var(--fg-2)
                                "{{ n.where }} · {{ n.note }}"
                            <a href="08 Notes Panel.dc.html#1b">
                              style: font:600 11.5px/1 var(--font-system);color:var(--primary-blue);text-decoration:none;white-space:nowrap
                              "Open"
                      <sc-if value="{{ tabIs.usage }}">
                        <div>
                          style: display:grid;grid-template-columns:auto minmax(0,1fr);gap:7px 18px;padding:10px 12px;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;background:var(--input-bg);font:500 12px/1.3 var(--font-system)
                          <sc-for list="{{ usage }}" as="u" hint-placeholder-count="6">
                            <span>
                              style: color:var(--fg-2)
                              "{{ u.k }}"
                            <span>
                              style: font-variant-numeric:tabular-nums
                              "{{ u.v }}"
                  <sc-if value="{{ showSteps }}">
                    <div>
                      style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:10px;overflow:hidden;background:var(--input-bg)
                      <sc-for list="{{ steps }}" as="s" hint-placeholder-count="6">
                        <div>
                          style: border-top:{{ s.bt }}
                          <button onClick="{{ s.toggle }}">
                            style: display:flex;align-items:center;gap:10px;width:100%;padding:9px 10px;border:none;background:transparent;cursor:pointer;color:var(--fg-1);text-align:left;font-family:var(--font-system)
                            <span>
                              style: display:flex;color:{{ s.tone }}
                              "{{ s.icon }}"
                            <span>
                              style: font:600 11px/1 var(--font-mono);color:var(--fg-2);width:12px
                              "{{ s.n }}"
                            <span>
                              style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                              <span>
                                style: font:600 12.5px/1.2 var(--font-system);color:{{ s.fg }}
                                "{{ s.title }}"
                              <span>
                                style: font:500 11px/1.25 var(--font-system);color:{{ s.metaFg }}
                                "{{ s.meta }}"
                            <span>
                              style: display:flex;color:var(--fg-3)
                              "{{ s.chev }}"
                          <sc-if value="{{ s.open }}">
                            <div>
                              style: display:flex;flex-direction:column;gap:8px;padding:0 10px 12px 32px;animation:{{ inAnim }}
                              <sc-for list="{{ s.probs }}" as="p">
                                <div>
                                  style: display:flex;gap:9px;padding:8px 10px;border-radius:8px;background:{{ p.bg }}
                                  <span>
                                    style: display:flex;color:{{ p.tone }};padding-top:1px
                                    "{{ p.icon }}"
                                  <span>
                                    style: font:500 12px/1.4 var(--font-system);text-wrap:pretty
                                    <b>
                                      style: font-weight:600
                                      "{{ p.title }}."
                                    "{{ p.text }}"
                              <sc-for list="{{ s.groups }}" as="g">
                                <div>
                                  style: display:flex;flex-direction:column;border:0.5px solid var(--depth-surface-stroke);border-radius:9px;overflow:hidden;background:var(--card-bg)
                                  <div>
                                    style: display:flex;align-items:center;gap:10px;padding:7px 10px
                                    <span>
                                      style: display:flex;color:var(--primary-blue)
                                      "{{ g.icon }}"
                                    <div>
                                      style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                                      <span>
                                        style: font:600 12px/1.2 var(--font-system)
                                        "{{ g.label }}"
                                      <span>
                                        style: font:500 11px/1.2 var(--font-mono);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                        "{{ g.path }}"
                                    <span>
                                      style: font:500 11px/1.2 var(--font-system);color:var(--fg-2);text-align:right
                                      "{{ g.meta }}"
                                    <sc-if value="{{ g.canUndo }}">
                                      <button onClick="{{ g.undo }}">
                                        style: height:22px;padding:0 7px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap;flex:none
                                        "{{ i.undoS }}{{ g.undoLabel }}"
                                  <sc-for list="{{ g.shown }}" as="f">
                                    <div>
                                      style: display:flex;align-items:center;gap:10px;padding:5px 10px 5px 34px;border-top:0.5px solid var(--depth-surface-stroke);min-height:32px;box-sizing:border-box
                                      <div>
                                        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
                                        <span>
                                          style: font:500 12px/1.25 var(--font-system);color:{{ f.fg }};white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                                          "{{ f.name }}"
                                        <sc-if value="{{ f.hasNote }}">
                                          <span>
                                            style: display:flex;align-items:center;gap:5px;font:500 11px/1.25 var(--font-system);color:{{ f.noteFg }}
                                            "{{ f.noteIcon }}{{ f.note }}"
                                      <sc-if value="{{ f.hasBtn }}">
                                        <button onClick="{{ f.undo }}">
                                          style: height:22px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 11px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
                                          "{{ f.btn }}"
                                  <sc-if value="{{ g.hasMore }}">
                                    <button onClick="{{ g.toggleMore }}">
                                      style: height:26px;border:none;border-top:0.5px solid var(--depth-surface-stroke);background:transparent;color:var(--primary-blue);font:600 11px/1 var(--font-system);cursor:pointer;text-align:left;padding:0 10px 0 34px
                                      "{{ g.moreLabel }}"
                              <sc-for list="{{ s.cmds }}" as="c">
                                <div>
                                  style: display:flex;align-items:flex-start;gap:9px;padding:7px 10px;border:0.5px solid var(--depth-surface-stroke);border-radius:9px;background:var(--card-bg)
                                  <span>
                                    style: display:flex;color:var(--fg-2);padding-top:1px
                                    "{{ i.term }}"
                                  <div>
                                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:5px
                                    <span>
                                      style: font:500 11.5px/1.4 var(--font-mono);overflow-wrap:anywhere
                                      "{{ c.c }}"
                                    <span>
                                      style: display:flex;align-items:center;gap:6px;font:500 11px/1 var(--font-system);color:{{ c.ink }}
                                      <span>
                                        style: width:6px;height:6px;border-radius:50%;background:{{ c.tone }}
                                      "{{ c.m }}"
                                  <a href="06 Terminal Panel.dc.html#1b" title="Open in Terminal Tab">
                                    style: display:flex;color:var(--primary-blue);padding-top:1px
                                    "{{ i.ext }}"
                              <sc-for list="{{ s.apprs }}" as="a">
                                <div>
                                  style: display:flex;align-items:center;gap:8px 10px;padding:7px 10px;border:0.5px solid var(--depth-surface-stroke);border-radius:9px;background:var(--card-bg);flex-wrap:wrap
                                  <span>
                                    style: display:flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:10px;background:{{ a.riskBg }};color:{{ a.riskInk }};font:700 10px/1 var(--font-system);letter-spacing:.4px
                                    "{{ i.shieldS }}{{ a.risk }}"
                                  <span>
                                    style: flex:1;min-width:140px;font:500 12px/1.3 var(--font-system)
                                    "{{ a.what }}"
                                  <span>
                                    style: display:flex;align-items:center;gap:5px;font:600 11.5px/1 var(--font-system);color:{{ a.ink }};white-space:nowrap
                                    "{{ a.icon }}{{ a.res }} · {{ a.time }}"
                              <sc-for list="{{ s.created }}" as="n">
                                <div>
                                  style: display:flex;align-items:center;gap:10px;padding:7px 10px;border:0.5px solid var(--depth-surface-stroke);border-radius:9px;background:var(--card-bg)
                                  <span>
                                    style: display:flex;color:var(--warning)
                                    "{{ i.note }}"
                                  <div>
                                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                                    <span>
                                      style: font:600 12px/1.2 var(--font-system)
                                      "{{ n.name }}"
                                    <span>
                                      style: font:500 11px/1.2 var(--font-system);color:var(--fg-2)
                                      "{{ n.where }} · {{ n.note }}"
                                  <a href="08 Notes Panel.dc.html#1b">
                                    style: font:600 11.5px/1 var(--font-system);color:var(--primary-blue);text-decoration:none
                                    "Open"
                              <sc-if value="{{ s.empty }}">
                                <span>
                                  style: font:500 12px/1.4 var(--font-system);color:var(--fg-2)
                                  "{{ s.emptyText }}"
                    <div>
                      style: font:500 11.5px/1.45 var(--font-system);color:var(--fg-2)
                      "{{ usageLine }}"
              <div>
                style: position:{{ act.pos }};bottom:0;display:flex;flex-wrap:wrap;gap:8px;padding:{{ act.pad }};margin:{{ act.mar }};background:{{ act.bg }};border-top:0.5px solid var(--glass-stroke);backdrop-filter:{{ act.blur }};-webkit-backdrop-filter:{{ act.blur }};z-index:3
                <sc-if value="{{ confirmOff }}">
                  <sc-for list="{{ actions }}" as="a" hint-placeholder-count="2">
                    <button onClick="{{ a.on }}" disabled="{{ a.dis }}">
                      style: flex:1 1 0;height:28px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap;opacity:{{ a.op }}
                      "{{ a.icon }}{{ a.label }}"
                  <div>
                    style: position:relative;flex:1 1 0;display:flex
                    <button onClick="{{ toggleMenu }}">
                      style: flex:1;height:28px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap
                      "{{ i.share }}Share and Export"
                    <sc-if value="{{ menu }}">
                      <div>
                        style: position:absolute;right:0;bottom:calc(100% + 6px);width:210px;padding:5px;border-radius:10px;background:var(--input-bg);backdrop-filter:blur(20px);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);display:flex;flex-direction:column;animation:{{ inAnim }}
                        <sc-for list="{{ menuItems }}" as="m" hint-placeholder-count="4">
                          <button onClick="{{ m.on }}" style-hover="background:var(--hover-bg)">
                            style: display:flex;align-items:center;gap:8px;height:28px;padding:0 8px;border:none;border-radius:6px;background:transparent;color:var(--fg-1);font:500 12.5px/1 var(--font-system);cursor:pointer;text-align:left
                            <span>
                              style: display:flex;color:var(--fg-2)
                              "{{ m.icon }}"
                            "{{ m.label }}"
                <sc-if value="{{ confirm }}">
                  <div>
                    style: flex:1 1 100%;display:flex;flex-direction:column;gap:8px;padding:10px 12px;border-radius:10px;background:color-mix(in srgb,var(--primary-blue) 8%,transparent);border:0.5px solid color-mix(in srgb,var(--primary-blue) 24%,transparent);animation:{{ inAnim }}
                    <sc-if value="{{ busyOff }}">
                      <div>
                        style: font:600 12.5px/1.3 var(--font-system)
                        "{{ confirmTitle }}"
                      <div>
                        style: font:500 11.5px/1.4 var(--font-system);color:var(--fg-2);text-wrap:pretty
                        "{{ confirmSub }}"
                      <div>
                        style: display:flex;gap:8px
                        <button onClick="{{ cancelConfirm }}">
                          style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
                          "Cancel"
                        <button onClick="{{ doUndo }}">
                          style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px
                          "{{ i.undo }}{{ confirmBtn }}"
                    <sc-if value="{{ busy }}">
                      <div>
                        style: display:flex;align-items:center;gap:8px;font:500 12px/1.3 var(--font-system)
                        "{{ spinner }}{{ busyText }}"
                <sc-if value="{{ hasFlash }}">
                  <div>
                    style: flex:1 1 100%;display:flex;align-items:center;gap:6px;font:500 11.5px/1.3 var(--font-system);color:var(--fg-2);animation:{{ inAnim }}
                    "{{ i.okS }}{{ flash }}"
      <sc-if value="{{ isPanel }}">
        <div>
          style: padding:10px 12px 12px;flex:none;border-top:0.5px solid var(--glass-stroke)
          <div>
            style: display:flex;flex-direction:column;gap:8px;padding:9px 10px;border-radius:12px;background:var(--input-bg);border:0.5px solid var(--glass-stroke)
            <span>
              style: font:500 13px/1.3 var(--font-system);color:var(--fg-3)
              "Ask me anything…"
            <div>
              style: display:flex;align-items:center;gap:6px
              <span>
                style: height:20px;padding:0 8px;border-radius:10px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);font:600 11px/20px var(--font-system)
                "Plan"
              <span>
                style: flex:1
              <span>
                style: width:24px;height:24px;border-radius:50%;background:color-mix(in srgb,var(--fg-1) 10%,transparent);color:var(--fg-3);display:grid;place-items:center
                "{{ i.up }}"
```
