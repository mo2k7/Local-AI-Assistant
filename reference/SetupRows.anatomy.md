# Setup rows (shared by Onboarding) — exact anatomy

Surface 12. Generated mechanically from `design/components/SetupRows.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see SetupRows.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<div>
  style: display:flex;flex-direction:column;gap:8px;font-family:var(--font-system);color:var(--fg-1);text-align:left
  <sc-for list="{{ rows }}" as="r" hint-placeholder-count="3">
    <sc-if value="{{ r.isKey }}">
      <div>
        style: display:flex;flex-direction:column;gap:7px
        <div>
          style: display:flex;gap:8px
          <div>
            style: flex:1;min-width:0;display:flex;align-items:center;gap:7px;height:32px;padding:0 10px;border-radius:8px;background:var(--input-bg);border:0.5px solid {{ r.bd }};box-sizing:border-box
            <span>
              style: display:flex;color:var(--fg-2)
              "{{ r.icon }}"
            <input value="{{ r.value }}" onChange="{{ r.onChange }}" placeholder="Paste your Gemini API key">
              style: flex:1;min-width:0;border:none;background:transparent;outline:none;font:500 12px/1 var(--font-mono);color:var(--fg-1)
          <button onClick="{{ r.onPaste }}">
            style: height:32px;padding:0 11px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
            "Paste"
          <button onClick="{{ r.check }}">
            style: height:32px;padding:0 11px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;opacity:{{ r.checkOp }}
            "Check Key"
        <sc-if value="{{ r.hasStatus }}">
          <div>
            style: display:flex;align-items:center;gap:6px;font:500 11.5px/1.35 var(--font-system);color:{{ r.statusFg }}
            "{{ r.statusIcon }}{{ r.statusText }}"
    <sc-if value="{{ r.isFolder }}">
      <div>
        style: display:flex;flex-wrap:wrap;align-items:center;gap:8px 10px;padding:8px 10px;border-radius:9px;background:var(--card-bg);border:0.5px solid var(--glass-stroke)
        <button onClick="{{ r.toggle }}">
          style: width:16px;height:16px;border-radius:4px;border:{{ r.boxBd }};background:{{ r.boxBg }};color:#fff;display:grid;place-items:center;padding:0;cursor:pointer;flex:none
          "{{ r.checkIcon }}"
        <span>
          style: display:flex;color:var(--primary-blue)
          "{{ r.icon }}"
        <div>
          style: flex:1 1 170px;min-width:170px;display:flex;flex-direction:column;gap:2px
          <span>
            style: font:500 12.5px/1.2 var(--font-mono);color:{{ r.fg }};white-space:nowrap
            "{{ r.path }}"
          <span>
            style: font:500 11px/1.3 var(--font-system);color:var(--fg-2)
            "{{ r.sub }}"
        <div>
          style: display:flex;gap:2px;padding:2px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 7%,transparent);flex:none;margin-left:auto;opacity:{{ r.segOp }}
          <sc-for list="{{ r.seg }}" as="s">
            <button onClick="{{ s.on }}">
              style: height:22px;padding:0 8px;border-radius:5px;border:none;background:{{ s.bg }};box-shadow:{{ s.sh }};color:{{ s.fg }};font:600 11px/1 var(--font-system);cursor:pointer;white-space:nowrap
              "{{ s.label }}"
    <sc-if value="{{ r.isPerm }}">
      <div>
        style: display:flex;align-items:center;gap:10px;padding:9px 10px;border-radius:9px;background:var(--card-bg);border:0.5px solid var(--glass-stroke)
        <span>
          style: width:28px;height:28px;border-radius:7px;background:{{ r.tile }};color:#fff;display:grid;place-items:center;flex:none
          "{{ r.icon }}"
        <div>
          style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
          <span>
            style: font:600 12.5px/1.2 var(--font-system)
            "{{ r.name }}"
          <span>
            style: font:500 11.5px/1.35 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "{{ r.why }}"
        <sc-if value="{{ r.hasBtn }}">
          <button onClick="{{ r.btn }}">
            style: height:26px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none;display:flex;align-items:center;gap:6px
            "{{ r.btnIcon }}{{ r.btnLabel }}"
        <sc-if value="{{ r.hasChip }}">
          <span>
            style: display:flex;align-items:center;gap:5px;height:22px;padding:0 8px;border-radius:11px;background:{{ r.chipBg }};color:{{ r.chipFg }};font:600 11px/1 var(--font-system);white-space:nowrap;flex:none
            "{{ r.chipIcon }}{{ r.chip }}"
    <sc-if value="{{ r.isInfo }}">
      <div>
        style: display:flex;gap:10px;align-items:flex-start;padding:2px 2px
        <span>
          style: width:28px;height:28px;border-radius:50%;background:{{ r.tint }};color:{{ r.iconFg }};display:grid;place-items:center;flex:none
          "{{ r.icon }}"
        <div>
          style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px;padding-top:2px
          <span>
            style: font:600 12.5px/1.25 var(--font-system)
            "{{ r.title }}"
          <span>
            style: font:500 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "{{ r.text }}"
    <sc-if value="{{ r.isRisk }}">
      <div>
        style: display:flex;align-items:center;gap:10px;padding:8px 10px;border-radius:9px;background:{{ r.band }};border:0.5px solid {{ r.bd }}
        <span>
          style: display:flex;color:{{ r.tone }}
          "{{ r.icon }}"
        <span>
          style: font:700 10px/1 var(--font-system);letter-spacing:.5px;color:{{ r.ink }};width:58px;flex:none
          "{{ r.label }}"
        <span>
          style: flex:1;min-width:0;font:500 12px/1.4 var(--font-system);text-wrap:pretty
          "{{ r.text }}"
    <sc-if value="{{ r.isHotkey }}">
      <div>
        style: display:flex;flex-direction:column;align-items:center;gap:10px;padding:16px 12px;border-radius:10px;background:var(--card-bg);border:0.5px solid {{ r.bd }}
        <div>
          style: display:flex;gap:6px
          <span>
            style: min-width:44px;height:40px;padding:0 10px;border-radius:8px;background:var(--input-bg);border:0.5px solid var(--glass-stroke);box-shadow:0 2px 0 var(--glass-stroke);display:grid;place-items:center;font:600 17px/1 var(--font-system);box-sizing:border-box
            "⌥"
          <span>
            style: min-width:100px;height:40px;padding:0 10px;border-radius:8px;background:var(--input-bg);border:0.5px solid var(--glass-stroke);box-shadow:0 2px 0 var(--glass-stroke);display:grid;place-items:center;font:600 13px/1 var(--font-system);box-sizing:border-box
            "Space"
        <span>
          style: display:flex;align-items:center;gap:6px;font:500 12px/1.3 var(--font-system);color:{{ r.fg }}
          "{{ r.stIcon }}{{ r.text }}"
        <button onClick="{{ r.change }}">
          style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer
          "Change Shortcut…"
```
