# Terminal (variant b) — exact anatomy

Surface 06. Generated mechanically from `design/components/TerminalPanel.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see TerminalPanel.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes tpSpin{to{transform:rotate(360deg)}} @keyframes tpBlink{0%,49%{opacity:1}50%,100%{opacity:0}} @keyframes tpRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}">
  style: width:1100px;height:720px;border-radius:12px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;position:relative;font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <div>
    style: display:grid;grid-template-columns:minmax(0,1fr) auto minmax(0,1fr);align-items:center;gap:12px;height:52px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
    <div>
      style: display:flex;align-items:center;gap:14px;min-width:0
      <div>
        style: display:flex;gap:8px;flex:none
        <span>
          style: width:12px;height:12px;border-radius:50%;background:#FF5F57;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
        <span>
          style: width:12px;height:12px;border-radius:50%;background:#FEBC2E;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
        <span>
          style: width:12px;height:12px;border-radius:50%;background:#28C840;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
      <div>
        style: display:flex;flex-direction:column;gap:2px;min-width:0
        <div>
          style: font:600 14px/1.2 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
          "Fix failing tests in ledger"
        <div>
          style: display:flex;align-items:center;gap:6px;font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);min-width:0
          <span>
            style: width:6px;height:6px;border-radius:50%;flex:none;background:{{ taskDot }}
          <span>
            style: white-space:nowrap;overflow:hidden;text-overflow:ellipsis
            "{{ taskSub }}"
    <div>
      style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
      <sc-for list="{{ tabs }}" as="tb" hint-placeholder-count="2">
        <button onClick="{{ tb.on }}">
          style: height:26px;padding:0 12px;border-radius:6px;border:none;background:{{ tb.bg }};box-shadow:{{ tb.sh }};color:{{ tb.fg }};font:600 12.5px/1 var(--font-system);display:flex;align-items:center;gap:6px;cursor:pointer;white-space:nowrap
          "{{ tb.icon }}{{ tb.label }}"
          <sc-if value="{{ tb.hasBadge }}">
            <span>
              style: width:7px;height:7px;border-radius:50%;background:{{ tb.badge }}
    <div>
      style: display:flex;justify-content:flex-end;align-items:center;gap:8px;min-width:0
      <div>
        style: display:flex;align-items:center;gap:6px;width:220px;height:28px;padding:0 6px 0 8px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke);box-sizing:border-box
        <span>
          style: display:flex;color:var(--fg-2)
          "{{ i.search }}"
        <input value="{{ q }}" onChange="{{ onQ }}" placeholder="Search commands and output">
          style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 12.5px/1 var(--font-system);color:var(--fg-1);padding:0
        <sc-if value="{{ hasQ }}">
          <button onClick="{{ clearQ }}" title="Clear">
            style: width:18px;height:18px;border-radius:50%;border:none;background:color-mix(in srgb,var(--fg-1) 14%,transparent);color:var(--fg-1);display:grid;place-items:center;cursor:pointer;padding:0
            "{{ i.xs }}"
  <sc-if value="{{ isTerm }}">
    <div>
      style: display:flex;align-items:center;gap:6px;height:38px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
      <sc-for list="{{ chips }}" as="c" hint-placeholder-count="5">
        <button onClick="{{ c.on }}">
          style: height:24px;padding:0 9px 0 8px;border-radius:999px;border:0.5px solid {{ c.bd }};background:{{ c.bg }};color:var(--fg-1);font:600 12px/1 var(--font-system);display:flex;align-items:center;gap:6px;cursor:pointer;white-space:nowrap
          <span>
            style: display:flex;color:{{ c.tone }}
            "{{ c.icon }}"
          "{{ c.label }}"
          <span>
            style: font:500 11px/1 var(--font-mono);color:var(--fg-2)
            "{{ c.n }}"
      <span>
        style: flex:1
      <span>
        style: font:400 11.5px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
        "{{ filterHint }}"
  <div>
    style: flex:1;min-height:0;display:flex;position:relative
    <sc-if value="{{ showSide }}">
      <div>
        style: width:296px;flex:none;border-right:0.5px solid var(--glass-stroke);display:flex;flex-direction:column;min-height:0
        <div>
          style: flex:1;min-height:0;overflow-y:auto;padding:6px 8px 10px;display:flex;flex-direction:column;gap:1px
          <sc-for list="{{ side }}" as="sd" hint-placeholder-count="8">
            <div>
              style: display:flex;flex-direction:column
              <sc-if value="{{ sd.isSect }}">
                <div>
                  style: display:flex;align-items:baseline;justify-content:space-between;gap:8px;padding:9px 8px 5px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);white-space:nowrap
                  <span>
                    "{{ sd.label }}"
                  <span>
                    style: text-transform:none;letter-spacing:0;font-weight:500;font-size:11px;overflow:hidden;text-overflow:ellipsis
                    "{{ sd.note }}"
              <sc-if value="{{ sd.isToggle }}">
                <button onClick="{{ sd.onClick }}" style-hover="background:var(--hover-bg)">
                  style: display:flex;align-items:center;gap:6px;height:30px;margin-top:6px;padding:0 8px;border-radius:7px;border:none;background:transparent;color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;text-align:left
                  <span>
                    style: display:flex;color:var(--fg-2)
                    "{{ sd.chev }}"
                  <span>
                    style: flex:1;white-space:nowrap
                    "{{ sd.label }}"
                  <span>
                    style: font:400 11px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
                    "{{ sd.note }}"
              <sc-if value="{{ sd.isRow }}">
                <div onClick="{{ sd.pick }}" style-hover="background:var(--hover-bg)">
                  style: display:flex;align-items:flex-start;gap:8px;padding:7px 8px;border-radius:7px;background:{{ sd.bg }};cursor:pointer
                  <span>
                    style: width:16px;height:16px;display:grid;place-items:center;color:{{ sd.tone }};flex:none;margin-top:1px
                    "{{ sd.icon }}"
                  <div>
                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                    <div>
                      style: font:500 12px/1.3 var(--font-mono);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                      <sc-for list="{{ sd.cmdSegs }}" as="g">
                        <span>
                          style: background:{{ g.bg }};border-radius:2px
                          "{{ g.t }}"
                    <div>
                      style: font:400 11px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                      "{{ sd.line2 }}"
        <sc-if value="{{ showFollow }}">
          <div>
            style: padding:8px;border-top:0.5px solid var(--glass-stroke)
            <button onClick="{{ followLive }}">
              style: width:100%;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px
              <span>
                style: width:7px;height:7px;border-radius:50%;background:var(--status-tool-call)
              "Follow Live Command"
    <sc-if value="{{ isTerm }}">
      <div ref="{{ mainRef }}" onScroll="{{ onScroll }}">
        style: flex:1;min-width:0;overflow-y:auto;padding:{{ mainPad }};box-sizing:border-box
        <div>
          style: display:flex;flex-direction:column;gap:{{ gapY }}
          <sc-for list="{{ items }}" as="it" hint-placeholder-count="5">
            <div>
              style: display:flex;flex-direction:column;position:{{ it.pos }};top:0;z-index:{{ it.z }};padding:{{ it.wpad }};background:{{ it.wbg }}
              <sc-if value="{{ it.isSect }}">
                <div>
                  style: display:flex;align-items:baseline;gap:10px;padding:10px 2px 2px
                  <span>
                    style: font:600 13px/1.2 var(--font-system)
                    "{{ it.label }}"
                  <span>
                    style: font:400 11.5px/1.2 var(--font-system);color:var(--fg-2)
                    "{{ it.note }}"
              <sc-if value="{{ it.isToggle }}">
                <button onClick="{{ it.onClick }}" style-hover="background:var(--hover-bg)">
                  style: display:flex;align-items:center;gap:8px;height:32px;padding:0 10px;border-radius:8px;border:0.5px dashed var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;text-align:left
                  <span>
                    style: display:flex;color:var(--fg-2)
                    "{{ it.chev }}"
                  <span>
                    "{{ it.label }}"
                  <span>
                    style: flex:1
                  <span>
                    style: font:400 11.5px/1 var(--font-system);color:var(--fg-2)
                    "{{ it.note }}"
              <sc-if value="{{ it.isHead }}">
                <div>
                  style: display:grid;grid-template-columns:20px minmax(0,1.5fr) minmax(0,1fr) 84px 118px 48px 14px;column-gap:10px;align-items:center;height:26px;padding:0 10px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);border-bottom:0.5px solid var(--glass-stroke)
                  <span>
                  <span>
                    "Command"
                  <span>
                    "Task"
                  <span>
                    "When"
                  <span>
                    "Result"
                  <span>
                    style: text-align:right
                    "Time"
                  <span>
              <sc-if value="{{ it.isRow }}">
                <div onClick="{{ it.toggle }}" style-hover="background:var(--hover-bg)">
                  style: display:grid;grid-template-columns:20px minmax(0,1.5fr) minmax(0,1fr) 84px 118px 48px 14px;column-gap:10px;align-items:center;min-height:32px;padding:0 10px;border-radius:7px;background:{{ it.bg }};cursor:pointer
                  <span>
                    style: display:grid;place-items:center;color:{{ it.tone }}
                    "{{ it.icon }}"
                  <span>
                    style: font:400 12px/1.3 var(--font-mono);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                    <sc-for list="{{ it.cmdSegs }}" as="g">
                      <span>
                        style: background:{{ g.bg }};border-radius:2px
                        "{{ g.t }}"
                  <span>
                    style: font:400 12px/1.3 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                    "{{ it.task }}"
                  <span>
                    style: font:400 11.5px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
                    "{{ it.when }}"
                  <span>
                    style: justify-self:start;font:600 10.5px/1 var(--font-system);padding:3px 7px;border-radius:999px;background:{{ it.pBg }};color:{{ it.pFg }};white-space:nowrap
                    "{{ it.pill }}"
                  <span>
                    style: text-align:right;font:400 11px/1 var(--font-mono);color:var(--fg-2)
                    "{{ it.dur }}"
                  <span>
                    style: display:flex;color:var(--fg-2)
                    "{{ it.chev }}"
              <sc-if value="{{ it.isEmpty }}">
                <div>
                  style: padding:18px 12px;font:400 12.5px/1.4 var(--font-system);color:var(--fg-2)
                  "{{ it.text }}"
              <sc-if value="{{ it.isBlock }}">
                <sc-if value="{{ it.hasLabel }}">
                  <div>
                    style: display:flex;align-items:center;gap:6px;padding:0 2px 6px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:{{ it.tone }}
                    <span>
                      style: width:6px;height:6px;border-radius:50%;background:{{ it.tone }}
                    "{{ it.label }}"
                <div>
                  style: border-radius:10px;border:1px solid {{ it.edge }};background:var(--card-bg);box-shadow:{{ it.sh }};overflow:hidden;animation:{{ anim }}
                  <div>
                    style: display:flex;align-items:flex-start;gap:10px;padding:9px 10px 9px 12px
                    <span>
                      style: width:18px;height:18px;display:grid;place-items:center;color:{{ it.tone }};flex:none;margin-top:1px
                      "{{ it.icon }}"
                    <div>
                      style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                      <div>
                        style: font:500 13px/1.4 var(--font-mono);overflow-wrap:anywhere
                        <span>
                          style: color:var(--fg-2)
                          "$"
                        <sc-for list="{{ it.cmdSegs }}" as="g">
                          <span>
                            style: background:{{ g.bg }};border-radius:2px
                            "{{ g.t }}"
                      <div>
                        style: font:400 11.5px/1.3 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                        "{{ it.meta }}"
                    <span>
                      style: font:600 10.5px/1 var(--font-system);padding:4px 7px;border-radius:999px;background:{{ it.pBg }};color:{{ it.pFg }};white-space:nowrap;flex:none;margin-top:1px
                      "{{ it.pill }}"
                    <span>
                      style: font:400 11px/1 var(--font-mono);color:var(--fg-2);font-variant-numeric:tabular-nums;min-width:38px;text-align:right;flex:none;margin-top:4px
                      "{{ it.dur }}"
                    <sc-if value="{{ it.canStop }}">
                      <button onClick="{{ it.stop }}" title="Stop (⌃C)" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                        style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap;flex:none
                        "{{ i.stop }}Stop"
                    <sc-if value="{{ it.hasActions }}">
                      <div>
                        style: display:flex;gap:2px;flex:none
                        <button onClick="{{ it.copy }}" title="Copy command" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
                          style: height:24px;padding:0 7px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);font:500 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:4px;white-space:nowrap
                          "{{ i.copy }}Copy"
                        <button onClick="{{ it.rerun }}" title="Run again · asks for approval again" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
                          style: height:24px;padding:0 7px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);font:500 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:4px;white-space:nowrap
                          "{{ i.rerun }}Re-run…"
                        <button onClick="{{ it.open }}" title="Open in Terminal.app at this folder" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
                          style: width:24px;height:24px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
                          "{{ i.open }}"
                  <sc-if value="{{ it.isWait }}">
                    <div>
                      style: padding:0 12px 12px 40px
                      <div>
                        style: max-width:540px
                        <dc-import name="ApprovalCard" variant="b" bare="{{ true }}" example="rm" custom="{{ it.card }}" on-decide="{{ it.onDecide }}" fast="{{ fast }}" reduce-motion="{{ rm }}" hint-size="100%,330px">
                  <sc-if value="{{ it.hasNote }}">
                    <div>
                      style: display:flex;align-items:center;gap:6px;padding:0 12px 8px 40px;font:500 11.5px/1.3 var(--font-system);color:{{ it.noteFg }}
                      <span>
                        style: display:flex
                        "{{ it.noteIcon }}"
                      "{{ it.note }}"
                  <sc-if value="{{ it.hasOut }}">
                    <div data-follow="{{ it.followAttr }}">
                      style: max-height:{{ it.maxH }};overflow-y:auto;border-top:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 3%,transparent);padding:8px 12px 10px 40px;font:400 12px/1.6 var(--font-mono);user-select:text
                      <sc-for list="{{ it.lines }}" as="ln">
                        <div>
                          style: white-space:pre-wrap;overflow-wrap:anywhere;color:{{ ln.fg }}
                          <sc-for list="{{ ln.segs }}" as="g">
                            <span>
                              style: background:{{ g.bg }};border-radius:2px
                              "{{ g.t }}"
                      "{{ it.cursor }}"
                  <sc-if value="{{ it.noOut }}">
                    <div>
                      style: border-top:0.5px solid var(--glass-stroke);padding:7px 12px 8px 40px;font:400 11.5px/1.3 var(--font-system);color:var(--fg-2);display:flex;align-items:center;gap:6px
                      "{{ it.noOutText }}{{ it.cursor }}"
    <sc-if value="{{ isTimeline }}">
      <div>
        style: flex:1;display:grid;place-items:center
        <div>
          style: max-width:360px;display:flex;flex-direction:column;align-items:center;gap:10px;text-align:center
          <span>
            style: width:40px;height:40px;border-radius:10px;display:grid;place-items:center;background:color-mix(in srgb,var(--primary-blue) 12%,transparent);color:var(--primary-blue)
            "{{ i.listLg }}"
          <div>
            style: font:600 15px/1.3 var(--font-system)
            "Timeline"
          <div>
            style: font:400 12.5px/1.5 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "The live log from surface 01 goes here. Every command in the Terminal tab is also a step on it, with the same approval card."
          <button onClick="{{ toTerm }}">
            style: height:28px;padding:0 12px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
            "Show Terminal"
    <sc-if value="{{ showJump }}">
      <div>
        style: position:absolute;left:{{ jumpL }};right:0;bottom:14px;display:flex;justify-content:center;pointer-events:none
        <button onClick="{{ jumpLive }}">
          style: pointer-events:auto;display:inline-flex;align-items:center;gap:7px;height:28px;padding:0 12px;border-radius:999px;border:1px solid {{ jumpBd }};background:var(--input-bg);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;box-shadow:var(--depth-floating-shadow)
          <span>
            style: width:7px;height:7px;border-radius:50%;background:{{ jumpDot }}
          "{{ jumpText }}"
          <span>
            style: display:flex;color:var(--fg-2)
            "{{ i.down }}"
    <sc-if value="{{ toast.show }}">
      <div>
        style: position:absolute;left:0;right:0;bottom:52px;display:flex;justify-content:center;pointer-events:none
        <div>
          style: display:inline-flex;align-items:center;gap:7px;height:30px;padding:0 13px 0 10px;border-radius:999px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1 var(--font-system);white-space:nowrap;animation:{{ anim }}
          <span>
            style: display:flex;color:var(--success)
            "{{ i.check }}"
          "{{ toast.text }}"
  <div>
    style: display:flex;align-items:center;gap:14px;height:28px;padding:0 14px;flex:none;border-top:0.5px solid var(--glass-stroke);font:400 11px/1 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden
    <span>
      style: font-family:var(--font-mono);color:var(--fg-1)
      "zsh · ~/Code/ledger"
    <span>
      "Allowed folders ~/Code, ~/Downloads"
    <span>
      "Network asks first"
    <span>
      "sudo needs Touch ID"
    <span>
      style: flex:1
    <span>
      style: color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));font-weight:500;cursor:pointer
      "Shell Rules…"
```
