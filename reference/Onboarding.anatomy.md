# First run (variant a) — exact anatomy

Surface 12. Generated mechanically from `design/components/Onboarding.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see Onboarding.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes obIn{from{opacity:0;transform:translateY(5px)}to{opacity:1;transform:none}} @keyframes obFade{from{opacity:0}to{opacity:1}} @keyframes obSpin{to{transform:rotate(360deg)}} input::placeholder{color:var(--fg-3)}
<div>
  style: position:relative;width:1100px;height:700px;font-family:var(--font-system);color:var(--fg-1);text-align:left
  <sc-if value="{{ isA }}" hint-placeholder-val="{{ true }}">
    <div>
      style: position:absolute;left:190px;top:90px;width:720px;height:520px;border-radius:12px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;overflow:hidden
      <div>
        style: width:210px;flex:none;border-right:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 3%,transparent);display:flex;flex-direction:column
        <div>
          style: display:flex;gap:8px;height:46px;align-items:center;padding:0 16px;flex:none
          <span>
            style: width:12px;height:12px;border-radius:50%;background:#FF5F57
          <span>
            style: width:12px;height:12px;border-radius:50%;background:color-mix(in srgb,var(--fg-1) 14%,transparent)
          <span>
            style: width:12px;height:12px;border-radius:50%;background:color-mix(in srgb,var(--fg-1) 14%,transparent)
        <div>
          style: display:flex;align-items:center;gap:9px;padding:4px 18px 18px
          <span>
            style: width:30px;height:30px;border-radius:9px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);display:grid;place-items:center;box-shadow:0 0 0 4px color-mix(in srgb,var(--primary-blue) 7%,transparent)
            "{{ i.brain }}"
          <span>
            style: font:700 14px/1 var(--font-system)
            "AI Agent"
        <div>
          style: display:flex;flex-direction:column;gap:2px;padding:0 10px
          <sc-for list="{{ rail }}" as="s" hint-placeholder-count="7">
            <button onClick="{{ s.on }}">
              style: display:flex;align-items:center;gap:9px;height:30px;padding:0 8px;border:none;border-radius:7px;background:{{ s.bg }};color:{{ s.fg }};cursor:{{ s.cur }};text-align:left;font:{{ s.font }}
              <span>
                style: width:18px;height:18px;border-radius:50%;display:grid;place-items:center;flex:none;background:{{ s.dotBg }};color:{{ s.dotFg }};border:{{ s.dotBd }};box-sizing:border-box;font:700 9.5px/1 var(--font-system)
                "{{ s.mark }}"
              "{{ s.label }}"
        <span>
          style: flex:1
        <div>
          style: padding:14px 18px;font:500 11px/1.45 var(--font-system);color:var(--fg-2)
          "Everything here can be changed later in Settings."
      <div>
        style: flex:1;min-width:0;display:flex;flex-direction:column
        <div>
          style: flex:1;min-height:0;overflow-y:auto;padding:40px 36px 18px
          <div>
            style: display:flex;flex-direction:column;gap:16px;animation:{{ stepAnim }}
            <div>
              style: display:flex;flex-direction:column;gap:7px
              <span>
                style: font:600 11px/1 var(--font-system);color:var(--fg-2)
                "{{ cur.kicker }}"
              <h2>
                style: margin:0;font:700 22px/1.2 var(--font-system);letter-spacing:-0.3px
                "{{ cur.title }}"
              <p>
                style: margin:0;font:500 13px/1.5 var(--font-system);color:var(--fg-2);text-wrap:pretty
                "{{ cur.body }}"
            <dc-import name="SetupRows" rows="{{ cur.rows }}" hint-size="100%,160px">
            <sc-if value="{{ cur.hasSugg }}">
              <div>
                style: display:flex;flex-wrap:wrap;gap:6px
                <sc-for list="{{ sugg }}" as="c">
                  <span>
                    style: height:28px;padding:0 11px;border-radius:14px;background:color-mix(in srgb,var(--primary-blue) 8%,transparent);color:var(--fg-1);font:500 12px/28px var(--font-system)
                    "{{ c }}"
        <div>
          style: display:flex;gap:10px;padding:14px 36px 18px;border-top:0.5px solid var(--glass-stroke);flex:none
          <button onClick="{{ back }}">
            style: flex:1 1 0;height:30px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;opacity:{{ backOp }}
            "Back"
          <button onClick="{{ next }}" title="{{ nextTip }}">
            style: flex:1 1 0;height:30px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:{{ nextCur }};opacity:{{ nextOp }}
            "{{ nextLabel }}"
  <sc-if value="{{ isPanelV }}" hint-placeholder-val="{{ false }}">
    <div>
      style: position:absolute;left:660px;top:30px;width:400px;height:640px;border-radius:20px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden
      <div>
        style: display:flex;align-items:center;gap:9px;height:48px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
        <span>
          style: width:26px;height:26px;border-radius:8px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);display:grid;place-items:center
          "{{ i.brainS }}"
        <span>
          style: font:600 14px/1 var(--font-system)
          "AI Agent"
        <span>
          style: flex:1
        <span>
          style: font:500 11.5px/1 var(--font-system);color:var(--fg-2)
          "{{ headRight }}"
      <div ref="{{ scRef }}">
        style: flex:1;min-height:0;overflow-y:auto;padding:14px 14px 16px;display:flex;flex-direction:column;gap:12px
        <sc-if value="{{ isB }}">
          <div>
            style: display:flex;flex-direction:column;gap:6px;padding:4px 2px 2px
            <span>
              style: font:700 19px/1.2 var(--font-system);letter-spacing:-0.2px
              "Good afternoon"
            <span>
              style: font:500 12.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
              "Connect Gemini to start. The rest is optional: skip anything, and it asks when a task first needs it."
          <div>
            style: display:flex;gap:3px
            <sc-for list="{{ bProg }}" as="p" hint-placeholder-count="5">
              <span>
                style: flex:1;height:4px;border-radius:2px;background:{{ p.bg }};transition:background 250ms
          <div>
            style: display:flex;flex-direction:column;border-radius:12px;background:var(--card-bg);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-surface-shadow)
            <sc-for list="{{ bItems }}" as="it" hint-placeholder-count="5">
              <div>
                style: border-top:{{ it.bt }}
                <button onClick="{{ it.toggle }}">
                  style: display:flex;align-items:center;gap:10px;width:100%;padding:10px 12px;border:none;background:transparent;cursor:pointer;color:var(--fg-1);text-align:left;font-family:var(--font-system)
                  <span>
                    style: width:20px;height:20px;border-radius:50%;display:grid;place-items:center;flex:none;background:{{ it.dotBg }};color:{{ it.dotFg }};border:{{ it.dotBd }};box-sizing:border-box
                    "{{ it.mark }}"
                  <span>
                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                    <span>
                      style: font:600 13px/1.2 var(--font-system)
                      "{{ it.title }}"
                    <span>
                      style: font:500 11.5px/1.25 var(--font-system);color:{{ it.stFg }}
                      "{{ it.status }}"
                  <span>
                    style: display:flex;color:var(--fg-3)
                    "{{ it.chev }}"
                <sc-if value="{{ it.open }}">
                  <div>
                    style: display:flex;flex-direction:column;gap:10px;padding:0 12px 12px;animation:{{ inAnim }}
                    <span>
                      style: font:500 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
                      "{{ it.body }}"
                    <dc-import name="SetupRows" rows="{{ it.rows }}" hint-size="100%,120px">
                    <sc-if value="{{ it.hasDone }}">
                      <button onClick="{{ it.done }}">
                        style: height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer
                        "{{ it.doneLabel }}"
          <sc-if value="{{ bAllDone }}">
            <div>
              style: display:flex;align-items:center;gap:8px;padding:9px 11px;border-radius:10px;background:color-mix(in srgb,var(--success) 10%,transparent);font:500 12px/1.4 var(--font-system);animation:{{ inAnim }}
              <span>
                style: display:flex;color:var(--success)
                "{{ i.ok }}"
              "All set. This list goes away after your first task."
        <sc-if value="{{ isC }}">
          <sc-for list="{{ feed }}" as="f" hint-placeholder-count="2">
            <div>
              style: display:flex;flex-direction:column;animation:{{ inAnim }}
              <sc-if value="{{ f.isGreet }}">
                <div>
                  style: display:flex;flex-direction:column;align-items:center;gap:12px;padding:40px 8px 10px;text-align:center
                  <span>
                    style: width:54px;height:54px;border-radius:16px;background:color-mix(in srgb,var(--primary-blue) 14%,transparent);color:var(--primary-blue);display:grid;place-items:center;box-shadow:0 0 0 8px color-mix(in srgb,var(--primary-blue) 6%,transparent)
                    "{{ i.brainL }}"
                  <span>
                    style: font:700 19px/1.2 var(--font-system)
                    "Good afternoon"
                  <span>
                    style: font:500 12.5px/1.45 var(--font-system);color:var(--fg-2);max-width:300px;text-wrap:pretty
                    "{{ f.text }}"
                  <div>
                    style: display:flex;flex-direction:column;gap:6px;width:100%;padding-top:6px
                    <sc-for list="{{ f.chips }}" as="c">
                      <button onClick="{{ c.on }}" style-hover="background:color-mix(in srgb,var(--primary-blue) 12%,transparent)">
                        style: height:32px;padding:0 12px;border-radius:9px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--primary-blue) 6%,transparent);color:var(--fg-1);font:500 12.5px/1 var(--font-system);cursor:pointer;text-align:left;display:flex;align-items:center;gap:8px
                        <span>
                          style: display:flex;color:var(--primary-blue)
                          "{{ c.icon }}"
                        "{{ c.label }}"
              <sc-if value="{{ f.isUser }}">
                <div>
                  style: align-self:flex-end;max-width:290px;padding:8px 11px;border-radius:12px;background:color-mix(in srgb,var(--primary-blue) 12%,transparent);font:500 12.5px/1.4 var(--font-system)
                  "{{ f.text }}"
              <sc-if value="{{ f.isNode }}">
                <div>
                  style: display:flex;align-items:flex-start;gap:9px;padding:2px 4px;font:500 12px/1.4 var(--font-system)
                  <span>
                    style: display:flex;color:{{ f.tone }};padding-top:1px
                    "{{ f.icon }}"
                  <span>
                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
                    <span>
                      "{{ f.text }}"
                    <sc-if value="{{ f.hasSub }}">
                      <span>
                        style: font-size:11.5px;color:var(--fg-2)
                        "{{ f.sub }}"
                  <sc-if value="{{ f.hasBtn }}">
                    <button onClick="{{ f.btn }}">
                      style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                      "{{ f.btnLabel }}"
              <sc-if value="{{ f.isCard }}">
                <div>
                  style: display:flex;flex-direction:column;border-radius:12px;background:var(--card-bg);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-surface-shadow);overflow:hidden
                  <div>
                    style: display:flex;align-items:center;gap:9px;padding:9px 12px;background:color-mix(in srgb,var(--primary-blue) 8%,transparent)
                    <span>
                      style: display:flex;color:var(--primary-blue)
                      "{{ f.icon }}"
                    <span>
                      style: font:700 10.5px/1 var(--font-system);letter-spacing:.5px;color:color-mix(in srgb,var(--primary-blue) 72%,var(--fg-1))
                      "{{ f.caps }}"
                  <div>
                    style: display:flex;flex-direction:column;gap:10px;padding:12px
                    <span>
                      style: font:600 13.5px/1.3 var(--font-system)
                      "{{ f.title }}"
                    <span>
                      style: font:500 12px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
                      "{{ f.body }}"
                    <dc-import name="SetupRows" rows="{{ f.rows }}" hint-size="100%,80px">
                    <sc-if value="{{ f.hasFoot }}">
                      <span>
                        style: font:500 11px/1.4 var(--font-system);color:var(--fg-2)
                        "{{ f.foot }}"
                    <div>
                      style: display:flex;gap:8px
                      <sc-for list="{{ f.btns }}" as="b">
                        <button onClick="{{ b.on }}" title="{{ b.tip }}">
                          style: flex:1 1 0;height:28px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:{{ b.cur }};opacity:{{ b.op }};white-space:nowrap
                          "{{ b.label }}"
      <div>
        style: padding:10px 12px 12px;flex:none;border-top:0.5px solid var(--glass-stroke)
        <div>
          style: display:flex;flex-direction:column;gap:8px;padding:9px 10px;border-radius:12px;background:var(--input-bg);border:0.5px solid var(--glass-stroke);opacity:{{ comp.op }}
          <span>
            style: font:500 13px/1.3 var(--font-system);color:var(--fg-3)
            "{{ comp.ph }}"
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
