# Settings (variant a) — exact anatomy

Surface 11. Generated mechanically from `design/components/Settings.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see Settings.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes stIn{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes stFade{from{opacity:0}to{opacity:1}} @keyframes stPop{from{opacity:0;transform:scale(.96)}to{opacity:1;transform:none}} @keyframes stFlash{0%{box-shadow:0 0 0 3px rgba(0,122,255,.5)}100%{box-shadow:0 0 0 0 rgba(0,122,255,0)}} input::placeholder{color:var(--fg-3)}
<div>
  style: width:980px;height:660px;border-radius:12px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;overflow:hidden;position:relative;font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <div>
    style: width:220px;flex:none;border-right:0.5px solid var(--glass-stroke);display:flex;flex-direction:column;min-height:0;background:color-mix(in srgb,var(--fg-1) 3%,transparent)
    <div>
      style: display:flex;gap:8px;height:52px;align-items:center;padding:0 16px;flex:none
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FF5F57
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FEBC2E
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#28C840
    <div>
      style: padding:0 10px 8px;flex:none
      <div>
        style: display:flex;align-items:center;gap:7px;height:28px;padding:0 9px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-2)
        "{{ i.search }}"
        <input value="{{ navQ }}" onChange="{{ onNavQ }}" placeholder="Search">
          style: flex:1;min-width:0;border:none;background:transparent;outline:none;font:500 12.5px/1 var(--font-system);color:var(--fg-1)
    <div>
      style: flex:1;min-height:0;overflow-y:auto;padding:2px 10px 12px;display:flex;flex-direction:column;gap:10px
      <sc-for list="{{ nav }}" as="g" hint-placeholder-count="2">
        <div>
          style: display:flex;flex-direction:column;gap:1px
          <sc-if value="{{ g.hasTitle }}">
            <div>
              style: font:600 11px/1 var(--font-system);color:var(--fg-2);padding:8px 8px 6px
              "{{ g.title }}"
          <sc-for list="{{ g.items }}" as="it">
            <button onClick="{{ it.on }}">
              style: display:flex;align-items:center;gap:9px;height:30px;padding:0 8px;border:none;border-radius:7px;background:{{ it.bg }};color:{{ it.fg }};cursor:pointer;text-align:left;font:500 13px/1 var(--font-system)
              <span>
                style: width:20px;height:20px;border-radius:5px;background:{{ it.tile }};color:#fff;display:grid;place-items:center;flex:none
                "{{ it.icon }}"
              <span>
                style: flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                "{{ it.label }}"
              <sc-if value="{{ it.hasBadge }}">
                <span>
                  style: font:500 11.5px/1 var(--font-system);color:{{ it.badgeFg }}
                  "{{ it.badge }}"
  <div>
    style: flex:1;min-width:0;display:flex;flex-direction:column
    <div>
      style: display:flex;align-items:center;gap:10px;height:52px;padding:0 20px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
      <span>
        style: display:flex;color:var(--fg-3)
        "{{ i.chevL }}"
      <span>
        style: display:flex;color:var(--fg-3)
        "{{ i.chevR }}"
      <span>
        style: font:700 15px/1 var(--font-system);margin-left:4px
        "{{ paneTitle }}"
    <div ref="{{ scrollRef }}">
      style: flex:1;min-height:0;overflow-y:auto;padding:18px 26px 30px
      <div>
        style: max-width:620px;margin:0 auto;display:flex;flex-direction:column;gap:18px;animation:{{ paneAnim }}
        <sc-if value="{{ hasHero }}">
          <div>
            style: display:flex;align-items:center;gap:14px;padding:4px 2px 0
            <span>
              style: width:44px;height:44px;border-radius:11px;background:{{ hero.tile }};color:#fff;display:grid;place-items:center;flex:none
              "{{ hero.icon }}"
            <div>
              style: flex:1;min-width:0;display:flex;flex-direction:column;gap:4px
              <span>
                style: font:700 17px/1.2 var(--font-system)
                "{{ hero.name }}"
              <span>
                style: font:500 12.5px/1.35 var(--font-system);color:var(--fg-2)
                "{{ hero.desc }}"
            <span>
              style: font:500 12px/1.3 var(--font-system);color:var(--fg-2);text-align:right
              "{{ hero.summary }}"
        <sc-if value="{{ hasIntro }}">
          <p>
            style: margin:0;font:500 12.5px/1.5 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "{{ intro }}"
        <sc-if value="{{ isSentences }}">
          <div>
            style: display:flex;flex-direction:column;gap:10px
            <div>
              style: display:flex;align-items:center;gap:8px;height:32px;padding:0 10px;border-radius:8px;background:var(--input-bg);border:0.5px solid var(--glass-stroke);color:var(--fg-2)
              "{{ i.search }}"
              <input value="{{ q }}" onChange="{{ onQ }}" placeholder="Search what it can do, like “Trash” or “sudo”">
                style: flex:1;min-width:0;border:none;background:transparent;outline:none;font:500 13px/1 var(--font-system);color:var(--fg-1)
              <sc-if value="{{ hasQ }}">
                <button onClick="{{ clearQ }}">
                  style: width:18px;height:18px;border-radius:50%;border:none;background:color-mix(in srgb,var(--fg-1) 14%,transparent);color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
                  "{{ i.xS }}"
            <div>
              style: display:flex;flex-wrap:wrap;gap:6px
              <sc-for list="{{ chips }}" as="c" hint-placeholder-count="5">
                <button onClick="{{ c.on }}">
                  style: height:24px;padding:0 10px;border-radius:12px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 5%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                  "{{ c.label }}"
        <sc-for list="{{ sections }}" as="sec" hint-placeholder-count="2">
          <div data-sec="{{ sec.id }}">
            style: display:flex;flex-direction:column;gap:7px
            <div>
              style: display:flex;align-items:center;gap:9px;padding:0 4px
              <sc-if value="{{ sec.hasTile }}">
                <span>
                  style: width:20px;height:20px;border-radius:5px;background:{{ sec.tile }};color:#fff;display:grid;place-items:center;flex:none
                  "{{ sec.icon }}"
              <div>
                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                <span>
                  style: font:600 13px/1.2 var(--font-system)
                  "{{ sec.title }}"
                <sc-if value="{{ sec.hasNote }}">
                  <span>
                    style: font:500 11.5px/1.35 var(--font-system);color:var(--fg-2);text-wrap:pretty
                    "{{ sec.note }}"
              <sc-if value="{{ sec.hasAct }}">
                <button onClick="{{ sec.act.on }}">
                  style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap
                  "{{ sec.act.icon }}{{ sec.act.label }}"
            <div>
              style: display:flex;flex-direction:column;border-radius:10px;background:var(--card-bg);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-surface-shadow)
              <sc-if value="{{ sec.empty }}">
                <div>
                  style: padding:14px 12px;font:500 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
                  "{{ sec.emptyText }}"
              <sc-for list="{{ sec.rows }}" as="r">
                <div>
                  style: border-top:{{ r.bt }};border-radius:{{ r.rad }};animation:{{ r.anim }}
                  <sc-if value="{{ r.isForm }}">
                    <div>
                      style: display:flex;align-items:center;gap:10px;padding:9px 12px;min-height:44px;box-sizing:border-box
                      <sc-if value="{{ r.hasIcon }}">
                        <span>
                          style: display:flex;color:{{ r.iconFg }}
                          "{{ r.icon }}"
                      <div>
                        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                        <div>
                          style: display:flex;align-items:center;gap:7px;flex-wrap:wrap
                          <span>
                            style: font:500 13px/1.25 var(--font-system)
                            "{{ r.label }}"
                          <sc-if value="{{ r.hasMono }}">
                            <span>
                              style: font:500 12px/1.3 var(--font-mono);padding:1px 6px;border-radius:5px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
                              "{{ r.mono }}"
                          <sc-if value="{{ r.hasBadge }}">
                            <span>
                              style: display:flex;align-items:center;gap:4px;height:18px;padding:0 6px;border-radius:9px;background:{{ r.badgeBg }};color:{{ r.badgeFg }};font:700 9.5px/1 var(--font-system);letter-spacing:.4px
                              "{{ r.badgeIcon }}{{ r.badge }}"
                        <sc-if value="{{ r.hasSub }}">
                          <span>
                            style: font:500 11.5px/1.35 var(--font-system);color:{{ r.subFg }};text-wrap:pretty
                            "{{ r.sub }}"
                      <sc-if value="{{ r.hasSeg }}">
                        <div>
                          style: display:flex;gap:2px;padding:2px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 7%,transparent);flex:none
                          <sc-for list="{{ r.seg }}" as="s">
                            <button onClick="{{ s.on }}" title="{{ s.tip }}">
                              style: height:22px;padding:0 9px;border-radius:5px;border:none;background:{{ s.bg }};box-shadow:{{ s.sh }};color:{{ s.fg }};opacity:{{ s.op }};cursor:{{ s.cur }};font:600 11.5px/1 var(--font-system);white-space:nowrap;display:flex;align-items:center;gap:4px
                              "{{ s.icon }}{{ s.label }}"
                      <sc-if value="{{ r.hasTog }}">
                        <button onClick="{{ r.tog.on }}">
                          style: width:32px;height:19px;border-radius:10px;border:none;background:{{ r.tog.bg }};position:relative;padding:0;cursor:pointer;flex:none;transition:background 150ms
                          <span>
                            style: position:absolute;top:2px;left:{{ r.tog.x }};width:15px;height:15px;border-radius:50%;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.25);transition:left 150ms
                      <sc-if value="{{ r.hasChip }}">
                        <span>
                          style: font:600 12px/1 var(--font-mono);padding:5px 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:var(--input-bg)
                          "{{ r.chip }}"
                      <sc-for list="{{ r.btns }}" as="b">
                        <button onClick="{{ b.on }}">
                          style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none;display:flex;align-items:center;gap:5px
                          "{{ b.icon }}{{ b.label }}"
                      <sc-if value="{{ r.hasX }}">
                        <button onClick="{{ r.x }}" title="Remove">
                          style: width:22px;height:22px;border-radius:50%;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                          "{{ i.minus }}"
                    <sc-if value="{{ r.isEditing }}">
                      <div>
                        style: display:flex;flex-direction:column;gap:10px;padding:2px 12px 12px 38px;animation:{{ inAnim }}
                        <div>
                          style: display:grid;grid-template-columns:110px minmax(0,1fr);gap:9px 12px;align-items:center;font:500 12px/1.3 var(--font-system)
                          <span>
                            style: color:var(--fg-2)
                            "Exactly"
                          <span>
                            style: font:500 11.5px/1.45 var(--font-mono);padding:6px 8px;border-radius:6px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);overflow-wrap:anywhere
                            "{{ r.ed.exact }}"
                          <span>
                            style: color:var(--fg-2)
                            "Where"
                          <div>
                            style: display:flex;align-items:center;gap:8px;flex-wrap:wrap
                            <span>
                              style: font:500 12px/1.3 var(--font-mono)
                              "{{ r.ed.where }}"
                            <button onClick="{{ r.ed.change }}">
                              style: height:22px;padding:0 8px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-1);font:600 11px/1 var(--font-system);cursor:pointer
                              "Change…"
                          <span>
                            style: color:var(--fg-2)
                            "Came from"
                          <span>
                            "{{ r.ed.from }}"
                          <span>
                            style: color:var(--fg-2)
                            "Remove if unused"
                          <div>
                            style: display:flex;gap:2px;padding:2px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 7%,transparent);justify-self:start
                            <sc-for list="{{ r.ed.exp }}" as="s">
                              <button onClick="{{ s.on }}">
                                style: height:22px;padding:0 9px;border-radius:5px;border:none;background:{{ s.bg }};box-shadow:{{ s.sh }};color:{{ s.fg }};font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                                "{{ s.label }}"
                        <div>
                          style: display:flex;gap:8px
                          <button onClick="{{ r.ed.remove }}">
                            style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
                            "Remove Rule"
                          <button onClick="{{ r.ed.done }}">
                            style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
                            "Done"
                  <sc-if value="{{ r.isSentence }}">
                    <div>
                      style: display:flex;align-items:center;gap:10px;padding:9px 12px;min-height:42px;box-sizing:border-box;position:relative
                      <div>
                        style: flex:1;min-width:0;font:500 13px/1.7 var(--font-system);text-wrap:pretty
                        <span>
                          "{{ r.pre }}"
                        <span>
                          style: position:relative;display:inline-block;white-space:nowrap
                          <button onClick="{{ r.pill.on }}">
                            style: white-space:nowrap;height:22px;padding:0 6px 0 8px;border-radius:6px;border:0.5px solid {{ r.pill.bd }};background:{{ r.pill.bg }};color:{{ r.pill.fg }};font:600 12.5px/1 var(--font-system);cursor:pointer;display:inline-flex;align-items:center;gap:3px;vertical-align:1px
                            "{{ r.pill.label }}{{ i.chevDS }}"
                          <sc-if value="{{ r.menuOpen }}">
                            <div>
                              style: position:absolute;left:0;top:calc(100% + 4px);width:300px;padding:5px;border-radius:10px;background:var(--input-bg);backdrop-filter:blur(20px);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);display:flex;flex-direction:column;z-index:6;animation:{{ inAnim }}
                              <sc-for list="{{ r.menu }}" as="m">
                                <button onClick="{{ m.on }}" title="{{ m.tip }}" style-hover="background:var(--hover-bg)">
                                  style: display:flex;align-items:flex-start;gap:8px;padding:7px 8px;border:none;border-radius:6px;background:transparent;color:var(--fg-1);cursor:{{ m.cur }};opacity:{{ m.op }};text-align:left;font-family:var(--font-system)
                                  <span>
                                    style: display:flex;width:14px;color:var(--primary-blue);padding-top:1px
                                    "{{ m.check }}"
                                  <span>
                                    style: display:flex;flex-direction:column;gap:3px
                                    <span>
                                      style: font:600 12.5px/1.2 var(--font-system)
                                      "{{ m.label }}"
                                    <span>
                                      style: font:500 11.5px/1.35 var(--font-system);color:var(--fg-2)
                                      "{{ m.sentence }}"
                        <span>
                          "{{ r.post }}"
                        <sc-if value="{{ r.hasMono }}">
                          <span>
                          <span>
                            style: font:500 12px/1.3 var(--font-mono);padding:1px 6px;border-radius:5px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
                            "{{ r.mono }}"
                        <span>
                          "{{ r.tail }}"
                        <sc-if value="{{ r.hasBadge }}">
                          <span>
                            style: display:inline-flex;align-items:center;gap:4px;height:18px;padding:0 6px;margin-left:6px;border-radius:9px;background:{{ r.badgeBg }};color:{{ r.badgeFg }};font:700 9.5px/1 var(--font-system);letter-spacing:.4px;vertical-align:1px
                            "{{ r.badgeIcon }}{{ r.badge }}"
                      <sc-if value="{{ r.hasX }}">
                        <button onClick="{{ r.x }}" title="Remove">
                          style: width:22px;height:22px;border-radius:50%;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                          "{{ i.minus }}"
                  <sc-if value="{{ r.isRuleS }}">
                    <div>
                      style: display:flex;align-items:flex-start;gap:10px;padding:10px 12px;box-sizing:border-box
                      <span>
                        style: width:20px;height:20px;border-radius:5px;background:{{ r.tile }};color:#fff;display:grid;place-items:center;flex:none;margin-top:1px
                        "{{ r.icon }}"
                      <div>
                        style: flex:1;min-width:0;display:flex;flex-direction:column;gap:6px
                        <div>
                          style: font:500 13px/1.55 var(--font-system);text-wrap:pretty
                          "{{ r.pre }}"
                          <span>
                            style: font:500 12px/1.3 var(--font-mono);padding:1px 6px;border-radius:5px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
                            "{{ r.mono }}"
                          "{{ r.post }}"
                        <div>
                          style: display:flex;align-items:center;gap:8px
                          <span>
                            style: width:90px;height:4px;border-radius:2px;background:color-mix(in srgb,var(--fg-1) 10%,transparent);overflow:hidden;flex:none
                            <span>
                              style: display:block;height:100%;width:{{ r.meter }};background:{{ r.meterBg }};border-radius:2px
                          <span>
                            style: font:500 11.5px/1.3 var(--font-system);color:{{ r.usedFg }}
                            "{{ r.used }}"
                        <span>
                          style: font:500 11.5px/1.3 var(--font-system);color:var(--fg-2)
                          "{{ r.from }}"
                      <sc-for list="{{ r.btns }}" as="b">
                        <button onClick="{{ b.on }}">
                          style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
                          "{{ b.label }}"
        <sc-if value="{{ noResults }}">
          <div>
            style: padding:30px 0;text-align:center;font:500 13px/1.5 var(--font-system);color:var(--fg-2)
            "Nothing matches “{{ q }}”."
  <sc-if value="{{ hasToast }}">
    <div>
      style: position:absolute;left:50%;bottom:18px;transform:translateX(-50%);display:flex;align-items:center;gap:12px;padding:8px 8px 8px 14px;border-radius:10px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1.2 var(--font-system);white-space:nowrap;z-index:8;animation:{{ inAnim }}
      <span>
        style: display:flex;color:var(--success)
        "{{ i.ok }}"
      "{{ toast.text }}"
      <sc-if value="{{ toast.hasUndo }}">
        <button onClick="{{ toast.undo }}">
          style: height:24px;padding:0 10px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer
          "Undo"
  <sc-if value="{{ hasSheet }}">
    <div>
      style: position:absolute;inset:0;background:rgba(0,0,0,.18);display:flex;justify-content:center;align-items:flex-start;padding-top:70px;z-index:10;animation:stFade 150ms ease-out
      <div>
        style: width:320px;padding:20px 18px 16px;border-radius:14px;background:var(--input-bg);backdrop-filter:blur(30px);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);display:flex;flex-direction:column;align-items:center;gap:10px;text-align:center;animation:{{ popAnim }}
        <span>
          style: width:48px;height:48px;border-radius:50%;background:{{ sheet.tint }};color:{{ sheet.tone }};display:grid;place-items:center
          "{{ sheet.icon }}"
        <div>
          style: font:700 14px/1.3 var(--font-system)
          "{{ sheet.title }}"
        <div>
          style: font:500 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
          "{{ sheet.body }}"
        <div>
          style: display:flex;gap:8px;width:100%;padding-top:6px
          <button onClick="{{ sheet.cancel }}">
            style: flex:1 1 0;height:30px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer
            "Cancel"
          <button onClick="{{ sheet.ok }}">
            style: flex:1 1 0;height:30px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px
            "{{ sheet.okIcon }}{{ sheet.okLabel }}"
        <sc-if value="{{ sheet.hasFoot }}">
          <div>
            style: font:500 11px/1.3 var(--font-system);color:var(--fg-3)
            "{{ sheet.foot }}"
```
