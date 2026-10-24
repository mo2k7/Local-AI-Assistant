# Input area — exact anatomy

Surface 02. Generated mechanically from `design/components/Composer.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see Composer.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes cpBlink{0%,49%{opacity:1}50%,100%{opacity:0}} @keyframes cpRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} textarea::placeholder{color:var(--fg-3)}
<div onMouseEnter="{{ hoverOn }}" onMouseLeave="{{ hoverOff }}">
  style: position:relative;padding:8px 12px 10px;display:flex;flex-direction:column;gap:7px;border-top:0.5px solid var(--glass-stroke);font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <sc-if value="{{ menuOpen }}">
    <div>
      style: position:absolute;left:12px;right:12px;bottom:calc(100% - 4px);z-index:6;border-radius:12px;background:var(--input-bg);backdrop-filter:blur(22px) saturate(180%);-webkit-backdrop-filter:blur(22px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);padding:5px;display:flex;flex-direction:column;gap:1px;animation:{{ anim }}
      <div>
        style: display:flex;align-items:center;justify-content:space-between;padding:7px 8px 5px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
        <span>
          "{{ menuTitle }}"
        <span>
          style: text-transform:none;letter-spacing:0;font-weight:500;font-family:var(--font-mono)
          "{{ menuQuery }}"
      <sc-for list="{{ menuItems }}" as="m" hint-placeholder-count="5">
        <button onMouseDown="{{ m.pick }}" onMouseEnter="{{ m.hover }}">
          style: display:flex;align-items:center;gap:10px;padding:6px 8px;border-radius:7px;border:none;background:{{ m.bg }};color:var(--fg-1);text-align:left;cursor:pointer;font-family:var(--font-system)
          <span>
            style: width:24px;height:24px;border-radius:6px;display:grid;place-items:center;flex:none;background:{{ m.iconBg }};color:{{ m.tone }}
            "{{ m.iconEl }}"
          <span>
            style: display:flex;flex-direction:column;gap:2px;flex:1;min-width:0
            <span>
              style: font:500 13px/1.2 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-family:{{ m.tFont }}
              "{{ m.title }}"
            <span>
              style: font:400 11px/1.25 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
              "{{ m.sub }}"
          <span>
            style: font:500 11px/1 var(--font-mono);color:var(--fg-2);flex:none
            "{{ m.kbd }}"
      <sc-if value="{{ menuEmpty }}">
        <div>
          style: padding:8px 8px 10px;font:400 12.5px/1.3 var(--font-system);color:var(--fg-2)
          "No matches. Keep typing, or press Esc."
  <sc-if value="{{ banner.show }}">
    <div>
      style: display:flex;align-items:center;gap:7px;height:26px;padding:0 8px 0 9px;border-radius:8px;background:{{ banner.bg }};font:500 12px/1 var(--font-system);color:var(--fg-1);animation:{{ anim }}
      <span>
        style: display:flex;color:{{ banner.tone }}
        "{{ banner.icon }}"
      <span>
        style: flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis
        "{{ banner.text }}"
      <span>
        style: font:500 11px/1 var(--font-mono);color:var(--fg-2)
        "{{ banner.kbd }}"
  <div>
    style: border-radius:12px;background:var(--input-bg);border:1px solid {{ field.stroke }};box-shadow:{{ field.ring }};display:flex;flex-direction:column;gap:4px;padding:6px 6px 6px 7px;transition:box-shadow 150ms,border-color 150ms
    <sc-if value="{{ hasAtts }}">
      <div>
        style: display:flex;flex-wrap:wrap;gap:5px;padding:2px 0 2px 1px
        <sc-for list="{{ atts }}" as="a" hint-placeholder-count="2">
          <span>
            style: display:inline-flex;align-items:center;gap:5px;height:24px;padding:0 4px 0 7px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 5%,transparent);border:0.5px solid var(--glass-stroke);font:500 11.5px/1 var(--font-system);max-width:100%;animation:{{ anim }}
            <span>
              style: display:flex;color:{{ a.tone }}
              "{{ a.iconEl }}"
            <span>
              style: white-space:nowrap;overflow:hidden;text-overflow:ellipsis
              "{{ a.label }}"
            <span>
              style: color:var(--fg-2);font-weight:400;white-space:nowrap
              "{{ a.sub }}"
            <button onClick="{{ a.remove }}" title="Remove" style-hover="background:color-mix(in srgb,var(--fg-1) 10%,transparent)">
              style: width:16px;height:16px;border-radius:4px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;padding:0;cursor:pointer
              "{{ xs.x }}"
    <div>
      style: display:flex;flex-direction:column;min-width:0
      <sc-if value="{{ notTalking }}">
        <textarea ref="{{ taRef }}" rows="1" value="{{ text }}" onChange="{{ onText }}" onKeyDown="{{ onKey }}" onFocus="{{ onFocus }}" onBlur="{{ onBlur }}" placeholder="{{ placeholder }}">
          style: width:100%;display:block;border:none;outline:none;background:transparent;resize:none;font:400 14px/20px var(--font-system);color:var(--fg-1);padding:4px 4px 2px;margin:0;min-height:26px;max-height:180px;box-sizing:border-box;overflow-y:auto
      <sc-if value="{{ isTalking }}">
        <div>
          style: width:100%;min-height:26px;padding:4px 4px 2px;font:400 14px/20px var(--font-system);color:var(--fg-1);box-sizing:border-box;white-space:pre-wrap;overflow-wrap:anywhere
          "{{ text }}{{ talkSep }}"
          <span>
            style: color:color-mix(in srgb,var(--primary-blue) 75%,var(--fg-1))
            "{{ talkText }}"
          "{{ talkCaret }}"
    <div>
      style: display:flex;align-items:center;gap:4px
      <button onClick="{{ togglePlus }}" title="Quick Actions" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
        style: width:26px;height:26px;border-radius:999px;border:0.5px solid var(--glass-stroke);background:{{ plusBg }};color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
        "{{ s.plus }}"
      <button onClick="{{ toggleModeMenu }}" title="{{ modeUi.tip }}" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
        style: height:26px;padding:0 7px 0 8px;border-radius:999px;border:0.5px solid {{ modeUi.stroke }};background:{{ modeUi.bg }};color:{{ modeUi.fg }};font:600 12px/1 var(--font-system);display:flex;align-items:center;gap:5px;cursor:pointer;white-space:nowrap
        "{{ modeUi.iconEl }}{{ modeUi.label }}"
        <span>
          style: display:flex;opacity:.7
          "{{ xs.chevDown }}"
      <button onClick="{{ toggleDeep }}" title="Deep Think ⌘⇧D · stays on until you turn it off" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
        style: height:26px;padding:0 9px 0 8px;border-radius:999px;border:0.5px solid {{ deepUi.stroke }};background:{{ deepUi.bg }};color:{{ deepUi.fg }};font:600 12px/1 var(--font-system);display:flex;align-items:center;gap:5px;cursor:pointer;white-space:nowrap
        "{{ s.brain }}Deep Think"
      <span>
        style: flex:1
      <button onMouseDown="{{ micDown }}" title="Hold to talk · or hold fn" style-hover="background:{{ mic.hover }}">
        style: height:28px;min-width:28px;padding:{{ mic.pad }};border-radius:999px;border:none;background:{{ mic.bg }};color:{{ mic.fg }};display:flex;align-items:center;justify-content:center;gap:6px;cursor:pointer;flex:none;user-select:none;transition:background 150ms
        "{{ i.mic }}"
        <sc-if value="{{ isTalking }}">
          <span>
            style: display:flex;align-items:center;gap:2px;height:14px
            <sc-for list="{{ bars }}" as="b" hint-placeholder-count="10">
              <span>
                style: width:2px;border-radius:1px;background:currentColor;height:{{ b.h }}
          <span>
            style: font:500 11px/1 var(--font-mono);font-variant-numeric:tabular-nums
            "{{ talkTimer }}"
      <sc-if value="{{ showStop }}">
        <button onClick="{{ stop }}" title="Stop ⌘.">
          style: width:28px;height:28px;border-radius:50%;border:none;background:var(--fg-1);color:var(--panel-bg);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
          "{{ xs.stop }}"
      <sc-if value="{{ showSend }}">
        <button onClick="{{ send }}" title="{{ sendTip }}">
          style: width:28px;height:28px;border-radius:50%;border:none;background:{{ sendBg }};color:{{ sendFg }};display:grid;place-items:center;padding:0;flex:none;cursor:pointer;transition:background 150ms
          "{{ s.arrowUp }}"
  <div>
    style: display:flex;justify-content:space-between;gap:8px;padding:0 4px;font:400 10.5px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
    <span>
      style: overflow:hidden;text-overflow:ellipsis
      "{{ hintL }}"
    <span>
      "{{ hintR }}"
```
