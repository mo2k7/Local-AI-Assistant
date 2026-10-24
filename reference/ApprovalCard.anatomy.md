# Approval card (variant b) — exact anatomy

Surface 05. Generated mechanically from `design/components/ApprovalCard.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see ApprovalCard.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes acRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes acHalo{0%{transform:scale(1);opacity:.55}100%{transform:scale(1.9);opacity:0}} @keyframes acScan{0%,100%{opacity:.55}50%{opacity:1}}
<div ref="{{ rootRef }}" onMouseEnter="{{ hoverOn }}" onMouseLeave="{{ hoverOff }}">
  style: width:{{ rootW }};font-family:var(--font-system);color:var(--fg-1);text-align:left;display:grid;grid-template-columns:{{ cols }};column-gap:{{ gapX }}
  <sc-if value="{{ notBare }}">
    <div>
      style: position:relative
      <div>
        style: position:absolute;left:10.5px;top:0;bottom:0;border-left:1px solid var(--glass-stroke)
      <div>
        style: position:relative;margin:4px auto 0;width:22px;height:22px
        "{{ halo }}"
        <div>
          style: position:absolute;inset:0;border-radius:50%;background:{{ node.bg }};border:1px solid {{ node.bd }};display:grid;place-items:center;color:{{ node.fg }};box-sizing:border-box
          "{{ node.icon }}"
  <div>
    style: padding:{{ padY }};min-width:0;display:flex;flex-direction:column;gap:6px
    <sc-if value="{{ notBare }}">
      <div>
        style: display:flex;align-items:baseline;gap:6px;padding:3px 0;font:600 13px/1.35 var(--font-system)
        <span>
          style: flex:1;min-width:0
          "{{ headLine }}"
        <span>
          style: font:400 11px/1 var(--font-mono);color:{{ timer.fg }};font-variant-numeric:tabular-nums;white-space:nowrap
          "{{ timer.text }}"
    <sc-if value="{{ isOpen }}">
      <div>
        style: border-radius:12px;border:1px solid {{ r.edge }};background:linear-gradient({{ r.wash }},{{ r.wash }}),var(--card-bg);box-shadow:var(--depth-floating-shadow);overflow:hidden;animation:{{ anim }}
        <sc-if value="{{ isB }}">
          <div>
            style: display:flex;align-items:center;gap:8px;padding:9px 12px;background:{{ r.band }};border-bottom:0.5px solid {{ r.edge }}
            <span>
              style: display:flex;color:{{ r.ink }}
              "{{ riskIcon }}"
            <span>
              style: font:700 11px/1 var(--font-system);letter-spacing:.4px;text-transform:uppercase;color:{{ r.ink }}
              "{{ r.label }}"
            <span>
              style: font:500 11.5px/1 var(--font-system);color:var(--fg-2)
              "· {{ ex.tool }}"
            <span>
              style: flex:1
            <span>
              style: font:500 11px/1 var(--font-mono);color:{{ timer.fg }};white-space:nowrap
              "{{ timer.short }}"
        <div>
          style: padding:12px;display:flex;flex-direction:column;gap:10px
          <sc-if value="{{ isA }}">
            <div>
              style: display:flex;align-items:center;gap:8px
              <span>
                style: width:26px;height:26px;border-radius:50%;display:grid;place-items:center;flex:none;background:{{ r.chip }};color:{{ r.ink }}
                "{{ toolIcon }}"
              <span>
                style: display:inline-flex;align-items:center;gap:4px;height:20px;padding:0 7px;border-radius:999px;background:{{ r.chip }};color:{{ r.ink }};font:600 11px/1 var(--font-system);white-space:nowrap
                "{{ riskIconSm }}{{ r.label }}"
              <span>
                style: font:500 11.5px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
                "{{ ex.tool }}"
          <sc-if value="{{ notC }}">
            <div>
              style: font:600 15.5px/1.3 var(--font-system);letter-spacing:-0.15px;text-wrap:pretty
              "{{ ex.title }}"
          <sc-if value="{{ isC }}">
            <div>
              style: display:flex;align-items:flex-start;gap:9px
              <span>
                style: width:26px;height:26px;border-radius:50%;display:grid;place-items:center;flex:none;background:{{ r.chip }};color:{{ r.ink }}
                "{{ riskIcon }}"
              <div>
                style: display:flex;flex-direction:column;gap:3px;min-width:0
                <div>
                  style: font:700 10.5px/1.2 var(--font-system);letter-spacing:.4px;text-transform:uppercase;color:{{ r.ink }}
                  "{{ r.label }} · {{ ex.tool }}"
                <div>
                  style: font:500 14.5px/1.42 var(--font-system);text-wrap:pretty
                  "{{ ex.sentence }}"
          <div>
            style: display:flex;flex-direction:column;gap:4px
            <div>
              style: display:flex;align-items:baseline;justify-content:space-between;font:500 10.5px/1 var(--font-system);color:var(--fg-2)
              <span>
                "{{ ex.blockLabel }}"
              <span>
                style: font-family:var(--font-mono)
                "{{ lineCount }}"
            <div>
              style: max-height:132px;overflow-y:auto;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke);padding:7px 10px;font:400 11.5px/1.6 var(--font-mono);white-space:pre-wrap;overflow-wrap:anywhere;user-select:text
              "{{ block }}"
            <sc-if value="{{ hasMore }}">
              <div>
                style: font:500 10.5px/1.2 var(--font-system);color:var(--fg-2)
                "Scroll to read all {{ nLines }} lines. Every line runs."
          <sc-if value="{{ isA }}">
            <div>
              style: display:grid;grid-template-columns:76px minmax(0,1fr);gap:5px 10px;font:400 12px/1.42 var(--font-system)
              <sc-for list="{{ facts }}" as="f">
                <span>
                  style: color:var(--fg-2)
                  "{{ f.k }}"
                <span>
                  style: color:{{ f.fg }};font-weight:{{ f.w }};text-wrap:pretty
                  "{{ f.v }}"
            <div>
              style: font:400 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
              <span>
                style: color:var(--fg-1);font-weight:600
                "Why ·"
              "“{{ ex.why }}”"
          <sc-if value="{{ isB }}">
            <div>
              style: display:flex;flex-direction:column;border-radius:8px;border:0.5px solid var(--glass-stroke);overflow:hidden
              <sc-for list="{{ factsB }}" as="f">
                <div>
                  style: display:grid;grid-template-columns:84px minmax(0,1fr);gap:10px;padding:7px 10px;border-top:{{ f.bt }};font:400 12px/1.42 var(--font-system);background:{{ f.bg }}
                  <span>
                    style: color:var(--fg-2)
                    "{{ f.k }}"
                  <span>
                    style: color:{{ f.fg }};font-weight:{{ f.w }};text-wrap:pretty
                    "{{ f.v }}"
          <sc-if value="{{ isC }}">
            <div>
              style: display:flex;flex-direction:column;gap:5px;font:400 12px/1.42 var(--font-system)
              <div>
                style: display:flex;gap:7px
                <span>
                  style: display:flex;padding-top:2px;color:{{ undoTone }}
                  "{{ undoIcon }}"
                <span>
                  style: color:{{ undoFg }};font-weight:{{ undoW }};text-wrap:pretty
                  "{{ ex.undo }}"
              <div>
                style: display:flex;gap:7px;color:var(--fg-2)
                <span>
                  style: display:flex;padding-top:2px
                  "{{ permIcon }}"
                <span>
                  style: text-wrap:pretty
                  "Uses {{ ex.perm }}"
            <button onClick="{{ toggleMore }}">
              style: align-self:flex-start;display:inline-flex;align-items:center;gap:4px;border:none;background:transparent;padding:2px 0;color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));font:500 12px/1 var(--font-system);cursor:pointer
              "{{ moreLabel }}{{ moreChev }}"
            <sc-if value="{{ moreOpen }}">
              <div>
                style: display:flex;flex-direction:column;gap:6px;padding:9px 10px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 4%,transparent);font:400 12px/1.45 var(--font-system)
                <div>
                  <span>
                    style: color:var(--fg-2)
                    "Why ·"
                  "“{{ ex.why }}”"
                <div>
                  <span>
                    style: color:var(--fg-2)
                    "Asked by ·"
                  "{{ ex.step }}"
                <div>
                  <span>
                    style: color:var(--fg-2)
                    "Target ·"
                  <span>
                    style: font-family:var(--font-mono);font-size:11.5px
                    "{{ ex.target }}"
          <sc-if value="{{ isAuth }}">
            <div>
              style: display:flex;align-items:center;gap:12px;padding:10px 12px;border-radius:10px;background:color-mix(in srgb,var(--fg-1) 5%,transparent);border:0.5px solid var(--glass-stroke);animation:{{ anim }}
              <button onClick="{{ touch }}" title="Simulate Touch ID">
                style: width:44px;height:44px;border-radius:50%;border:1.5px solid {{ r.edge }};background:{{ r.chip }};color:{{ r.ink }};display:grid;place-items:center;cursor:pointer;padding:0;flex:none;animation:{{ scan }}
                "{{ finger }}"
              <div>
                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                <div>
                  style: font:600 13px/1.3 var(--font-system)
                  "{{ authTitle }}"
                <div>
                  style: font:400 11.5px/1.35 var(--font-system);color:var(--fg-2)
                  "Touch the sensor, or click the fingerprint in this prototype."
              <button onClick="{{ authCancel }}">
                style: height:28px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                "Cancel"
          <sc-if value="{{ showBtns }}">
            <sc-if value="{{ notC }}">
              <div>
                style: display:grid;grid-template-columns:1fr 1fr 1fr;gap:6px
                <sc-for list="{{ btns }}" as="b">
                  <button onClick="{{ b.run }}" title="{{ b.tip }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)" style-focus="outline:2px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);outline-offset:1px">
                    style: height:32px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:5px;padding:0 4px
                    "{{ b.icon }}{{ b.label }}"
            <sc-if value="{{ isC }}">
              <div>
                style: display:flex;flex-direction:column;gap:6px
                <div>
                  style: display:grid;grid-template-columns:1fr 1fr;gap:6px
                  <button onClick="{{ deny }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                    style: height:34px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 13px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap
                    "{{ i.x }}Deny"
                  <button onClick="{{ allowOnce }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                    style: height:34px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 13px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap
                    "{{ allowIcon }}Allow Once"
                <button onClick="{{ allowAlways }}" style-hover="background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1)">
                  style: height:28px;border-radius:7px;border:none;background:transparent;color:var(--fg-2);font:500 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                  "Always allow this exact action…"
          <div>
            style: display:flex;align-items:center;justify-content:space-between;gap:8px;font:500 10.5px/1.3 var(--font-system);color:{{ foot.fg }}
            <span>
              "{{ foot.text }}"
            <span>
              style: font-family:var(--font-mono);white-space:nowrap
              "{{ foot.kbd }}"
        <sc-if value="{{ isC }}">
          <div>
            style: height:2px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
            <div>
              style: height:100%;width:{{ timer.pct }};background:{{ r.ink }};opacity:.55
    <sc-if value="{{ isClosed }}">
      <div>
        style: display:flex;flex-direction:column;gap:3px;animation:{{ anim }}
        <div>
          style: display:flex;align-items:baseline;gap:6px;font:400 13px/1.35 var(--font-system);min-width:0
          <span>
            style: color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
            "{{ ex.title }}"
        <div>
          style: font:400 11.5px/1.4 var(--font-system);color:var(--fg-2);text-wrap:pretty
          "{{ closedNote }}"
        <div>
          style: display:flex;gap:10px;padding-top:2px
          <sc-if value="{{ isAlways }}">
            <span>
              style: font:500 11.5px/1 var(--font-system);color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));cursor:pointer
              "Edit in Settings › Tool Permissions"
          <button onClick="{{ reset }}">
            style: border:none;background:transparent;padding:0;font:500 11.5px/1 var(--font-system);color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1));cursor:pointer
            "Show Card Again"
```
