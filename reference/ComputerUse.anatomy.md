# Computer use (variant b) — exact anatomy

Surface 07. Generated mechanically from `design/components/ComputerUse.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see ComputerUse.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes cuSpin{to{transform:rotate(360deg)}} @keyframes cuPulse{0%,100%{transform:scale(1);opacity:.5}50%{transform:scale(1.25);opacity:.15}} @keyframes cuRise{from{opacity:0;transform:translateY(6px)}to{opacity:1;transform:none}} @keyframes cuDrop{from{opacity:0;transform:translate(-50%,-6px)}to{opacity:1;transform:translate(-50%,0)}} @keyframes cuBlink{0%,49%{opacity:1}50%,100%{opacity:0}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}" onMouseDown="{{ deskDown }}" onMouseEnter="{{ enter }}" onMouseLeave="{{ leave }}">
  style: position:relative;width:1280px;height:800px;overflow:hidden;border-radius:12px;background:{{ app.wall }};font-family:var(--font-system);color:var(--fg-1);text-align:left;user-select:none
  <div>
    style: position:absolute;left:0;top:0;right:0;height:26px;display:flex;align-items:center;gap:18px;padding:0 14px;background:{{ app.menu }};backdrop-filter:blur(20px);-webkit-backdrop-filter:blur(20px);font:500 13px/1 var(--font-system);color:{{ app.menuFg }};z-index:3
    <span>
      style: font-weight:700
      "Numbers"
    <span>
      "File"
    <span>
      "Edit"
    <span>
      "Insert"
    <span>
      "Table"
    <span>
      "Format"
    <span>
      "Window"
    <span>
      style: flex:1
    <span title="AI Agent">
      style: position:relative;display:flex;color:{{ app.menuFg }}
      "{{ i.brain }}"
      <span>
        style: position:absolute;right:-3px;bottom:-2px;width:7px;height:7px;border-radius:50%;background:{{ menuDot }};border:1.5px solid {{ app.menuSolid }}
    <span>
      "Thu Oct 22 10:14"
  <div onMouseMove="{{ appMove }}">
    style: position:absolute;left:36px;top:64px;width:300px;height:400px;border-radius:10px;background:{{ app.win }};box-shadow:0 18px 40px rgba(0,0,0,.22),0 0 0 0.5px {{ app.line }};overflow:hidden;display:flex;flex-direction:column
    <div>
      style: height:36px;display:flex;align-items:center;gap:8px;padding:0 12px;background:{{ app.bar }};border-bottom:0.5px solid {{ app.line }};flex:none
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#FF5F57
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#FEBC2E
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#28C840
      <span>
        style: flex:1;text-align:center;font:600 12.5px/1 var(--font-system);margin-right:46px
        "Receipts"
    <div>
      style: padding:8px;display:flex;flex-direction:column
      <sc-for list="{{ receipts }}" as="rc" hint-placeholder-count="6">
        <div>
          style: display:flex;align-items:center;gap:10px;height:52px;padding:0 8px;border-radius:7px;background:{{ rc.bg }};box-sizing:border-box
          <span>
            style: width:30px;height:40px;border-radius:3px;border:0.5px solid {{ app.line }};background:repeating-linear-gradient(180deg,{{ app.paper }} 0 5px,{{ app.win }} 5px 8px);flex:none
          <span>
            style: display:flex;flex-direction:column;gap:3px;min-width:0
            <span>
              style: font:500 12.5px/1.2 var(--font-system);white-space:nowrap
              "{{ rc.file }}"
            <span>
              style: font:400 11px/1.2 var(--font-system);color:var(--fg-2)
              "{{ rc.meta }}"
  <div onMouseMove="{{ appMove }}">
    style: position:absolute;left:360px;top:52px;width:690px;height:470px;border-radius:10px;background:{{ app.win }};box-shadow:0 22px 48px rgba(0,0,0,.25),0 0 0 0.5px {{ app.line }};overflow:hidden
    <div>
      style: height:36px;display:flex;align-items:center;gap:8px;padding:0 12px;background:{{ app.bar }};border-bottom:0.5px solid {{ app.line }}
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#FF5F57
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#FEBC2E
      <span>
        style: width:11px;height:11px;border-radius:50%;background:#28C840
      <span>
        style: flex:1;text-align:center;font:600 12.5px/1 var(--font-system);margin-right:46px
        "Budget 2026"
    <div>
      style: height:28px;display:flex;align-items:flex-end;gap:0;padding:0 16px;border-bottom:0.5px solid {{ app.line }}
      <sc-for list="{{ sheetTabs }}" as="t" hint-placeholder-count="3">
        <span>
          style: width:96px;height:24px;display:grid;place-items:center;font:500 12px/1 var(--font-system);border-radius:6px 6px 0 0;background:{{ t.bg }};color:{{ t.fg }}
          "{{ t.label }}"
    <div>
      style: position:absolute;left:20px;top:76px;font:600 16px/1 var(--font-system)
      "{{ sheetTitle }}"
    <div>
      style: position:absolute;left:20px;top:76px;width:566px
      <div>
        style: display:grid;grid-template-columns:96px 200px 150px 120px;height:28px;margin-top:0;align-items:center;font:600 11.5px/1 var(--font-system);color:var(--fg-2);border-bottom:1px solid {{ app.line }}
        <span>
          style: padding-left:8px
          "Date"
        <span>
          style: padding-left:8px
          "Merchant"
        <span>
          style: padding-left:8px
          "Category"
        <span>
          style: padding-right:10px;text-align:right
          "Amount"
      <sc-for list="{{ rows }}" as="r" hint-placeholder-count="6">
        <div>
          style: display:grid;grid-template-columns:96px 200px 150px 120px;height:30px;align-items:stretch;border-bottom:0.5px solid {{ app.line }};font:400 12.5px/1 var(--font-system)
          <sc-for list="{{ r.cells }}" as="cl">
            <span>
              style: display:flex;align-items:center;justify-content:{{ cl.jc }};padding:0 {{ cl.pr }} 0 8px;box-shadow:{{ cl.ring }};background:{{ cl.bg }};font-variant-numeric:tabular-nums;white-space:nowrap;overflow:hidden
              "{{ cl.text }}{{ cl.caret }}"
      <div>
        style: display:grid;grid-template-columns:96px 200px 150px 120px;height:32px;align-items:stretch;font:600 12.5px/1 var(--font-system);border-top:1px solid {{ app.line }}
        <span>
          style: display:flex;align-items:center;padding-left:8px
          "Total"
        <span>
        <span>
          style: display:flex;align-items:center;padding-left:8px;font:400 11px/1 var(--font-mono);color:var(--fg-2)
          "=SUM(D2:D7)"
        <span>
          style: display:flex;align-items:center;justify-content:flex-end;padding-right:10px;font-variant-numeric:tabular-nums;background:{{ total.bg }};box-shadow:{{ total.ring }};color:{{ total.fg }}
          "{{ total.text }}"
  <sc-if value="{{ mail.show }}">
    <div onMouseMove="{{ appMove }}">
      style: position:absolute;left:400px;top:150px;width:440px;height:300px;border-radius:10px;background:{{ app.win }};box-shadow:0 26px 56px rgba(0,0,0,.3),0 0 0 0.5px {{ app.line }};overflow:hidden;animation:{{ riseAnim }}
      <div>
        style: height:36px;display:flex;align-items:center;gap:8px;padding:0 10px 0 12px;background:{{ app.bar }};border-bottom:0.5px solid {{ app.line }}
        <span>
          style: width:11px;height:11px;border-radius:50%;background:#FF5F57
        <span>
          style: width:11px;height:11px;border-radius:50%;background:#FEBC2E
        <span>
          style: width:11px;height:11px;border-radius:50%;background:#28C840
        <span>
          style: flex:1;text-align:center;font:600 12.5px/1 var(--font-system)
          "October budget"
        <span>
          style: height:22px;padding:0 10px;border-radius:6px;display:flex;align-items:center;gap:5px;font:600 12px/1 var(--font-system);color:{{ app.menuFg }};background:{{ app.chip }};box-shadow:{{ mail.sendRing }}
          "{{ i.send }}Send"
      <div>
        style: display:flex;flex-direction:column;font:400 12.5px/1 var(--font-system)
        <div>
          style: display:flex;align-items:center;gap:10px;height:30px;padding:0 14px;border-bottom:0.5px solid {{ app.line }}
          <span>
            style: color:var(--fg-2);width:52px
            "To:"
          <span>
            "{{ mail.to }}{{ mail.caret }}"
        <div>
          style: display:flex;align-items:center;gap:10px;height:30px;padding:0 14px;border-bottom:0.5px solid {{ app.line }}
          <span>
            style: color:var(--fg-2);width:52px
            "Subject:"
          <span>
            "October budget"
        <div>
          style: padding:14px;display:flex;flex-direction:column;gap:12px;font:400 13px/1.5 var(--font-system)
          <span>
            "Hi Sam, here’s October. Six receipts, $412.63 in total. The Apple Store one is the new keyboard."
          <span>
            style: align-self:flex-start;display:inline-flex;align-items:center;gap:8px;height:34px;padding:0 12px 0 8px;border-radius:8px;border:0.5px solid {{ app.line }};background:{{ app.bar }}
            <span>
              style: width:22px;height:26px;border-radius:3px;background:#2BB24C;opacity:.85
            <span>
              style: display:flex;flex-direction:column;gap:2px
              <span>
                style: font:500 12px/1 var(--font-system)
                "Budget 2026.numbers"
              <span>
                style: font:400 10.5px/1 var(--font-system);color:var(--fg-2)
                "284 KB"
  <sc-if value="{{ isC }}">
    <div>
      style: position:absolute;inset:0;border-radius:12px;box-shadow:inset 0 0 0 3px {{ frame.c }};pointer-events:none;z-index:4;transition:box-shadow 300ms
    <div>
      style: position:absolute;left:50%;top:32px;transform:translateX(-50%);z-index:5;display:inline-flex;align-items:center;gap:6px;height:22px;padding:0 10px;border-radius:999px;background:{{ frame.c }};color:#fff;font:600 11px/1 var(--font-system);white-space:nowrap
      "{{ frame.icon }}{{ frame.text }}"
  "{{ cursorEl }}"
  <sc-if value="{{ banner.show }}">
    <div onMouseDown="{{ stop }}">
      style: position:absolute;left:50%;top:{{ banner.top }};transform:translateX(-50%);z-index:8;display:flex;align-items:center;gap:12px;padding:10px 10px 10px 14px;border-radius:12px;background:var(--input-bg);backdrop-filter:blur(24px) saturate(180%);-webkit-backdrop-filter:blur(24px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);animation:{{ dropAnim }};white-space:nowrap
      <span>
        style: width:28px;height:28px;border-radius:50%;display:grid;place-items:center;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1))
        "{{ i.hand }}"
      <div>
        style: display:flex;flex-direction:column;gap:3px
        <span>
          style: font:600 13px/1.2 var(--font-system)
          "You’re in control"
        <span>
          style: font:400 12px/1.2 var(--font-system);color:var(--fg-2)
          "{{ banner.text }}"
      <button onClick="{{ resume }}">
        style: height:28px;padding:0 12px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
        "Hand Back"
  <div onMouseDown="{{ stop }}">
    style: position:absolute;left:1060px;top:40px;width:200px;z-index:6;border-radius:12px;background:var(--input-bg);backdrop-filter:blur(24px) saturate(180%);-webkit-backdrop-filter:blur(24px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);overflow:hidden
    <button onClick="{{ toggleList }}">
      style: width:100%;display:flex;align-items:center;gap:8px;height:36px;padding:0 10px 0 12px;border:none;background:transparent;color:var(--fg-1);cursor:pointer;text-align:left
      <span>
        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
        <span>
          style: font:600 12px/1.1 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
          "Budget from receipts"
        <span>
          style: font:500 10.5px/1 var(--font-system);color:var(--fg-2)
          "{{ listSub }}"
      <span>
        style: display:flex;color:var(--fg-2)
        "{{ listChev }}"
    <div>
      style: height:3px;margin:0 12px;border-radius:2px;background:color-mix(in srgb,var(--fg-1) 8%,transparent);overflow:hidden
      <div>
        style: height:100%;width:{{ pct }};background:{{ progC }};border-radius:2px;transition:width 200ms
    <sc-if value="{{ listOpen }}">
      <div>
        style: padding:6px 6px 4px;display:flex;flex-direction:column;gap:1px
        <sc-for list="{{ steps }}" as="st" hint-placeholder-count="6">
          <div>
            style: display:flex;flex-direction:column
            <div>
              style: display:flex;align-items:flex-start;gap:8px;padding:5px 6px;border-radius:6px;background:{{ st.bg }}
              <span>
                style: width:14px;height:14px;display:grid;place-items:center;flex:none;margin-top:1px;color:{{ st.tone }}
                "{{ st.icon }}"
              <span>
                style: font:{{ st.w }} 11.5px/1.3 var(--font-system);color:{{ st.fg }};text-decoration:{{ st.deco }};text-wrap:pretty
                "{{ st.text }}"
            <sc-for list="{{ st.notes }}" as="n">
              <div>
                style: display:flex;gap:6px;padding:2px 6px 4px 28px;font:500 11px/1.3 var(--font-system);color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1))
                <span>
                  "You:"
                <span>
                  style: color:var(--fg-1);font-weight:400
                  "{{ n }}"
    <div>
      style: padding:7px 12px 9px;border-top:0.5px solid var(--glass-stroke);font:400 10.5px/1.35 var(--font-system);color:var(--fg-2)
      "Move your mouse or type and the agent stops at once."
  <sc-if value="{{ gate.show }}">
    <div onMouseDown="{{ stop }}">
      style: position:absolute;left:852px;top:{{ gate.top }};width:408px;z-index:7;border-radius:14px;background:var(--input-bg);backdrop-filter:blur(24px) saturate(180%);-webkit-backdrop-filter:blur(24px) saturate(180%);box-shadow:0 20px 44px rgba(0,0,0,.24);padding:4px;box-sizing:border-box;animation:{{ riseAnim }}
      <dc-import name="ApprovalCard" variant="b" bare="{{ true }}" example="move" custom="{{ gateCard }}" on-decide="{{ onGate }}" fast="{{ fast }}" reduce-motion="{{ rm }}" hint-size="100%,340px">
    <div>
      style: position:absolute;left:836px;top:{{ gate.lineTop }};width:16px;height:1.5px;background:color-mix(in srgb,var(--warning) 70%,transparent);z-index:6
  <sc-if value="{{ toast.show }}">
    <div>
      style: position:absolute;left:50%;bottom:{{ toast.bottom }};transform:translateX(-50%);z-index:9;display:inline-flex;align-items:center;gap:7px;height:30px;padding:0 13px 0 10px;border-radius:999px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1 var(--font-system);white-space:nowrap
      <span>
        style: display:flex;color:var(--success)
        "{{ i.check }}"
      "{{ toast.text }}"
  <div onMouseDown="{{ stop }}">
    style: position:absolute;left:50%;bottom:20px;transform:translateX(-50%);z-index:8;width:{{ bar.w }};border-radius:{{ bar.r }};background:var(--input-bg);backdrop-filter:blur(26px) saturate(180%);-webkit-backdrop-filter:blur(26px) saturate(180%);border:1px solid {{ bar.edge }};box-shadow:0 14px 34px rgba(0,0,0,.26);box-sizing:border-box;overflow:hidden
    <sc-if value="{{ isB }}">
      <div>
        style: display:flex;gap:3px;padding:0 14px;margin-top:8px
        <sc-for list="{{ segs }}" as="sg">
          <span>
            style: flex:1;height:3px;border-radius:2px;background:{{ sg.bg }}
    <div>
      style: display:flex;align-items:center;gap:10px;height:{{ bar.h }};padding:0 8px 0 10px
      "{{ barRing }}"
      <div>
        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
        <div>
          style: font:600 13px/1.2 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
          "{{ now.title }}"
        <div>
          style: font:500 11px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
          "{{ now.sub }}"
      <sc-if value="{{ isA }}">
        <div>
          style: display:flex;gap:3px;flex:none
          <sc-for list="{{ segs }}" as="sg">
            <span>
              style: width:12px;height:4px;border-radius:2px;background:{{ sg.bg }}
      <sc-if value="{{ showFixBtn }}">
        <button onClick="{{ toggleFix }}" title="Correct the agent" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
          style: width:30px;height:30px;border-radius:8px;border:none;background:{{ fixBg }};color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
          "{{ i.pencil }}"
      <sc-for list="{{ ctrls }}" as="b">
        <button onClick="{{ b.run }}" title="{{ b.tip }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
          style: height:30px;padding:0 11px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;gap:6px;flex:none
          "{{ b.icon }}{{ b.label }}"
    <sc-if value="{{ showFix }}">
      <div>
        style: display:flex;align-items:center;gap:8px;margin:0 8px 8px;height:32px;padding:0 4px 0 10px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 5%,transparent);border:0.5px solid var(--glass-stroke)
        <span>
          style: display:flex;color:var(--fg-2)
          "{{ i.pencil }}"
        <input ref="{{ fixRef }}" value="{{ fix }}" onChange="{{ onFix }}" onKeyDown="{{ onFixKey }}" placeholder="{{ fixPh }}">
          style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 12.5px/1 var(--font-system);color:var(--fg-1);padding:0
        <span>
          style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2);white-space:nowrap
          "hold fn to talk"
        <button onClick="{{ sendFix }}">
          style: width:24px;height:24px;border-radius:50%;border:none;background:{{ fixSendBg }};color:{{ fixSendFg }};display:grid;place-items:center;cursor:pointer;padding:0
          "{{ i.up }}"
```
