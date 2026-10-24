# Document viewer (variant a) — exact anatomy

Surface 09. Generated mechanically from `design/components/DocViewer.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see DocViewer.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes dvSpin{to{transform:rotate(360deg)}} @keyframes dvRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes dvFlash{0%{box-shadow:0 0 0 4px rgba(0,122,255,.45)}100%{box-shadow:0 0 0 2px rgba(0,122,255,.35)}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}">
  style: width:1100px;height:720px;border-radius:12px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;position:relative;font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <div>
    style: display:flex;align-items:center;gap:12px;height:52px;padding:0 12px 0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
    <div>
      style: display:flex;gap:8px;flex:none
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FF5F57
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FEBC2E
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#28C840
    <span>
      style: width:26px;height:30px;border-radius:4px;background:#E5484D;color:#fff;display:grid;place-items:center;font:700 8px/1 var(--font-system);flex:none;margin-left:6px
      "PDF"
    <div>
      style: display:flex;flex-direction:column;gap:2px;min-width:0;flex:1
      <div>
        style: font:600 14px/1.2 var(--font-system);white-space:nowrap
        "{{ fileTitle }}"
      <div>
        style: font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
        "{{ fileSub }}"
    <button onClick="{{ noteDoc }}">
      style: height:28px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:6px;white-space:nowrap
      "{{ i.note }}Make a Note"
    <button onClick="{{ openPreview }}">
      style: height:28px;padding:0 10px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:6px;white-space:nowrap
      "{{ i.open }}Open in Preview"
  <div>
    style: flex:1;min-height:0;display:flex
    <sc-if value="{{ isA }}">
      <div>
        style: width:92px;flex:none;border-right:0.5px solid var(--glass-stroke);overflow-y:auto;padding:12px 0;display:flex;flex-direction:column;align-items:center;gap:12px
        <sc-for list="{{ thumbs }}" as="t" hint-placeholder-count="6">
          <button onClick="{{ t.go }}">
            style: display:flex;flex-direction:column;align-items:center;gap:5px;border:none;background:transparent;cursor:pointer;padding:0
            <span>
              style: width:52px;height:67px;border-radius:3px;background:#fff;box-shadow:0 0 0 {{ t.ring }},0 1px 3px rgba(0,0,0,.15);display:flex;flex-direction:column;gap:3px;padding:7px 6px;box-sizing:border-box
              <span>
                style: height:3px;width:70%;background:#C9CCD3;border-radius:1px
              <span>
                style: height:2px;width:90%;background:#E2E4E8;border-radius:1px
              <span>
                style: height:2px;width:80%;background:#E2E4E8;border-radius:1px
              <span>
                style: height:2px;width:85%;background:{{ t.mark }};border-radius:1px
              <span>
                style: height:2px;width:60%;background:#E2E4E8;border-radius:1px
            <span>
              style: font:500 10.5px/1 var(--font-system);color:{{ t.fg }}
              "{{ t.n }}"
    <div>
      style: flex:1;min-width:0;display:flex;flex-direction:column;background:color-mix(in srgb,var(--fg-1) 4%,transparent)
      <sc-if value="{{ isB }}">
        <div>
          style: display:flex;align-items:center;gap:8px;height:36px;padding:0 12px;flex:none;border-bottom:0.5px solid var(--glass-stroke);font:500 12px/1 var(--font-system)
          <button onClick="{{ prevPage }}">
            style: width:24px;height:24px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
            "{{ i.up }}"
          <button onClick="{{ nextPage }}">
            style: width:24px;height:24px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
            "{{ i.down }}"
          <span>
            "Page {{ curPage }} of 6"
          <span>
            style: flex:1
          <span>
            style: color:var(--fg-2)
            "Select text to ask about it"
      <sc-if value="{{ editBar.show }}">
        <div>
          style: display:flex;align-items:center;gap:10px;min-height:38px;padding:5px 12px;flex:none;border-bottom:0.5px solid var(--glass-stroke);background:{{ editBar.bg }};font:500 12px/1.3 var(--font-system);box-sizing:border-box;animation:{{ anim }}
          <span>
            style: display:flex;color:{{ editBar.tone }}
            "{{ editBar.icon }}"
          <span>
            style: flex:1;min-width:0
            "{{ editBar.text }}"
          <sc-if value="{{ editBar.toggle }}">
            <div>
              style: display:flex;gap:2px;padding:2px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 7%,transparent)
              <sc-for list="{{ ba }}" as="b">
                <button onClick="{{ b.on }}">
                  style: height:22px;padding:0 9px;border-radius:5px;border:none;background:{{ b.bg }};box-shadow:{{ b.sh }};color:{{ b.fg }};font:600 11.5px/1 var(--font-system);cursor:pointer
                  "{{ b.label }}"
      <div ref="{{ docRef }}" onScroll="{{ onDocScroll }}" onMouseUp="{{ onSelect }}">
        style: flex:1;min-height:0;overflow-y:auto;position:relative;padding:18px 0 30px
        <sc-for list="{{ pages }}" as="pg" hint-placeholder-count="2">
          <div data-page="{{ pg.n }}">
            style: display:flex;flex-direction:column;align-items:center;gap:6px;margin-bottom:18px
            <div>
              style: position:relative;width:{{ pageW }};min-height:600px;background:#fff;color:#1d1d1f;box-shadow:0 1px 2px rgba(0,0,0,.12),0 6px 18px rgba(0,0,0,.08);padding:44px 46px 40px;box-sizing:border-box;display:flex;flex-direction:column;gap:10px;font-family:'Charter','Iowan Old Style',Georgia,serif;user-select:text
              <sc-if value="{{ pg.sticky.show }}">
                <div>
                  style: position:absolute;right:18px;top:16px;width:150px;padding:8px 9px;background:{{ pg.sticky.bg }};border:{{ pg.sticky.bd }};box-shadow:0 2px 6px rgba(0,0,0,.12);transform:rotate(1.2deg);font:500 10px/1.4 var(--font-system);color:#3a3000;z-index:2
                  "{{ pg.sticky.text }}"
              <sc-for list="{{ pg.blocks }}" as="b">
                <div data-pid="{{ b.id }}">
                  style: position:relative;border-radius:3px;padding:2px 4px;margin:0 -4px;background:{{ b.bg }};box-shadow:{{ b.sh }};outline:{{ b.ol }};outline-offset:1px;animation:{{ b.anim }};transition:background 250ms
                  <sc-if value="{{ b.hasMark }}">
                    <span onClick="{{ b.markClick }}">
                      style: position:absolute;left:-36px;top:1px;width:20px;height:20px;border-radius:50%;background:var(--primary-blue);color:#fff;display:grid;place-items:center;font:700 10.5px/1 var(--font-system);cursor:pointer
                      "{{ b.mark }}"
                  <sc-if value="{{ b.isTitle }}">
                    <div>
                      style: font:700 22px/1.2 inherit;letter-spacing:-0.3px
                      "{{ b.text }}"
                  <sc-if value="{{ b.isSub }}">
                    <div>
                      style: font:400 12px/1.4 inherit;color:#555
                      "{{ b.text }}"
                  <sc-if value="{{ b.isH }}">
                    <div>
                      style: font:700 13px/1.3 var(--font-system);letter-spacing:.2px;padding-top:6px
                      "{{ b.text }}"
                  <sc-if value="{{ b.isP }}">
                    <div>
                      style: font:400 12px/1.55 inherit;text-wrap:pretty
                      "{{ b.text }}"
                  <sc-if value="{{ b.isUl }}">
                    <div>
                      style: display:flex;flex-direction:column;gap:4px
                      <sc-for list="{{ b.items }}" as="li">
                        <div>
                          style: display:grid;grid-template-columns:12px 1fr;font:400 12px/1.5 inherit
                          <span>
                            "•"
                          <span>
                            "{{ li }}"
                  <sc-if value="{{ b.isKv }}">
                    <div>
                      style: display:grid;grid-template-columns:92px 1fr;gap:4px 10px;font:400 11.5px/1.45 inherit;margin-top:6px
                      <sc-for list="{{ b.rows }}" as="r">
                        <span>
                          style: font-weight:700
                          "{{ r.k }}"
                        <span>
                          "{{ r.v }}"
                  <sc-if value="{{ b.isTable }}">
                    <div>
                      style: display:flex;flex-direction:column;font:400 11.5px/1.4 inherit;border-top:1px solid #1d1d1f;border-bottom:1px solid #1d1d1f
                      <sc-for list="{{ b.trs }}" as="tr">
                        <div>
                          style: display:grid;grid-template-columns:1.2fr .6fr 1.6fr;gap:8px;padding:4px 0;border-top:{{ tr.bt }};font-weight:{{ tr.w }}
                          <sc-for list="{{ tr.cells }}" as="td">
                            <span>
                              "{{ td }}"
                  <sc-if value="{{ b.isRow }}">
                    <div>
                      style: display:grid;grid-template-columns:88px 1fr auto;gap:10px;align-items:baseline;font:400 11.5px/1.45 inherit;padding:1px 0
                      <span>
                        style: font-weight:700
                        "{{ b.when }}"
                      <span>
                        "{{ b.what }}"
                      <sc-if value="{{ b.hasTag }}">
                        <span>
                          style: font:600 9.5px/1 var(--font-system);padding:2px 5px;border-radius:999px;background:rgba(201,140,0,.16);color:#7A5200
                          "{{ b.tag }}"
              <span>
                style: flex:1
              <div>
                style: font:400 9.5px/1 var(--font-system);color:#8a8a8e;text-align:center
                "PHYS 210 · Fall 2026 · {{ pg.n }}"
    <div>
      style: width:{{ chatW }};flex:none;border-left:0.5px solid var(--glass-stroke);display:flex;flex-direction:column;min-height:0
      <div>
        style: display:flex;align-items:center;gap:8px;height:36px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
        <span>
          style: display:flex;color:var(--primary-blue)
          "{{ i.brain }}"
        <span>
          style: font:600 12.5px/1 var(--font-system)
          "Ask about this PDF"
        <span>
          style: flex:1
        <span>
          style: font:500 11px/1 var(--font-system);color:var(--fg-2)
          "Reads this file only"
      <div ref="{{ chatRef }}">
        style: flex:1;min-height:0;overflow-y:auto;padding:14px 14px 10px;display:flex;flex-direction:column;gap:14px
        <sc-if value="{{ isEmpty }}">
          <div>
            style: display:flex;flex-direction:column;gap:12px;padding-top:6px
            <div>
              style: font:600 15px/1.3 var(--font-system)
              "What would you like to know?"
            <div>
              style: font:400 12.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
              "Answers point to the page and passage they come from. Select any text in the PDF to ask about it."
            <div>
              style: display:flex;flex-direction:column;gap:2px;margin:0 -8px
              <sc-for list="{{ sugg }}" as="sg" hint-placeholder-count="4">
                <button onClick="{{ sg.on }}" style-hover="background:var(--hover-bg)">
                  style: display:flex;align-items:center;gap:9px;padding:8px 9px;border-radius:9px;border:none;background:transparent;color:var(--fg-1);font:400 13px/1.3 var(--font-system);cursor:pointer;text-align:left
                  <span>
                    style: display:flex;color:var(--fg-2)
                    "{{ sg.icon }}"
                  <span>
                    style: flex:1
                    "{{ sg.q }}"
        <sc-for list="{{ msgs }}" as="m" hint-placeholder-count="2">
          <div>
            style: display:flex;flex-direction:column;gap:6px;animation:{{ anim }}
            <sc-if value="{{ m.isUser }}">
              <div>
                style: align-self:flex-end;max-width:88%;display:flex;flex-direction:column;gap:6px;padding:8px 11px;border-radius:13px 13px 4px 13px;background:color-mix(in srgb,var(--primary-blue) 13%,var(--card-bg));border:0.5px solid color-mix(in srgb,var(--primary-blue) 18%,transparent)
                <sc-if value="{{ m.hasQuote }}">
                  <div>
                    style: padding-left:8px;border-left:2px solid color-mix(in srgb,var(--primary-blue) 50%,transparent);font:400 12px/1.45 var(--font-system);color:var(--fg-2);font-style:italic
                    "{{ m.quote }}"
                <div>
                  style: font:400 13.5px/1.45 var(--font-system)
                  "{{ m.text }}"
            <sc-if value="{{ m.isAgent }}">
              <div>
                style: display:flex;align-items:center;gap:6px;font:400 11.5px/1.2 var(--font-system);color:var(--fg-2)
                <span>
                  style: display:flex;color:{{ m.toolTone }}
                  "{{ m.toolIcon }}"
                "{{ m.tool }}"
              <sc-if value="{{ m.hasText }}">
                <div>
                  style: font:400 13.5px/1.55 var(--font-system);text-wrap:pretty
                  <sc-for list="{{ m.segs }}" as="s">
                    <sc-if value="{{ s.isText }}">
                      "{{ s.t }}"
                    <sc-if value="{{ s.isCite }}">
                      <button onClick="{{ s.on }}" title="{{ s.tip }}">
                        style: display:inline-flex;align-items:center;gap:3px;height:18px;padding:0 6px;margin:0 2px;border-radius:999px;border:none;vertical-align:1px;background:{{ s.bg }};color:{{ s.fg }};font:600 10.5px/1 var(--font-system);cursor:pointer
                        "{{ s.label }}"
                  "{{ m.caret }}"
              <sc-if value="{{ m.hasQuotes }}">
                <div>
                  style: display:flex;flex-direction:column;gap:6px
                  <sc-for list="{{ m.quotes }}" as="qt">
                    <button onClick="{{ qt.on }}" style-hover="background:var(--input-bg)">
                      style: display:flex;flex-direction:column;gap:4px;padding:8px 10px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:var(--card-bg);text-align:left;cursor:pointer;color:var(--fg-1)
                      <span>
                        style: font:600 10.5px/1 var(--font-system);color:var(--fg-2)
                        "Page {{ qt.p }} · exact text"
                      <span>
                        style: font:400 12px/1.45 Charter,Georgia,serif;text-wrap:pretty
                        "“{{ qt.t }}”"
              <sc-if value="{{ m.hasCard }}">
                <div>
                  style: margin-top:2px
                  <dc-import name="ApprovalCard" variant="b" bare="{{ true }}" example="mkdir" custom="{{ editCard }}" on-decide="{{ onEdit }}" reduce-motion="{{ rm }}" hint-size="100%,330px">
              <sc-if value="{{ m.hasResult }}">
                <div>
                  style: display:flex;align-items:center;gap:7px;font:500 12px/1.35 var(--font-system);color:{{ m.resFg }}
                  <span>
                    style: display:flex
                    "{{ m.resIcon }}"
                  "{{ m.res }}"
      <div>
        style: flex:none;padding:8px 12px 12px;display:flex;flex-direction:column;gap:7px;border-top:0.5px solid var(--glass-stroke)
        <sc-if value="{{ showMore }}">
          <div>
            style: display:flex;gap:5px;flex-wrap:wrap
            <sc-for list="{{ suggMore }}" as="sg">
              <button onClick="{{ sg.on }}">
                style: height:24px;padding:0 9px;border-radius:999px;border:0.5px solid var(--glass-stroke);background:var(--card-bg);color:var(--fg-1);font:500 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
                "{{ sg.short }}"
        <div>
          style: border-radius:12px;background:var(--input-bg);border:1px solid {{ fieldBd }};display:flex;flex-direction:column;gap:6px;padding:6px 6px 6px 10px
          <sc-if value="{{ hasQuote }}">
            <div>
              style: display:flex;align-items:flex-start;gap:6px;padding:5px 6px 5px 8px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 5%,transparent)
              <span>
                style: flex:1;min-width:0;font:400 11.5px/1.4 var(--font-system);color:var(--fg-2);font-style:italic;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden
                "p. {{ quotePage }} · “{{ quoteText }}”"
              <button onClick="{{ clearQuote }}">
                style: width:16px;height:16px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
                "{{ i.x }}"
          <div>
            style: display:flex;align-items:center;gap:6px
            <input ref="{{ inRef }}" value="{{ draft }}" onChange="{{ onDraft }}" onKeyDown="{{ onKey }}" onFocus="{{ fOn }}" onBlur="{{ fOff }}" placeholder="{{ ph }}">
              style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 13.5px/1 var(--font-system);color:var(--fg-1);padding:6px 0
            <button onClick="{{ send }}">
              style: width:28px;height:28px;border-radius:50%;border:none;background:{{ sendBg }};color:{{ sendFg }};display:grid;place-items:center;cursor:pointer;padding:0;flex:none
              "{{ i.arrow }}"
  <sc-if value="{{ selBar.show }}">
    <div>
      style: position:absolute;left:{{ selBar.x }};top:{{ selBar.y }};z-index:10;display:flex;gap:2px;padding:3px;border-radius:9px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);animation:{{ anim }}
      <button onMouseDown="{{ askSel }}" style-hover="background:var(--hover-bg)">
        style: height:26px;padding:0 9px;border-radius:6px;border:none;background:transparent;color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap
        "{{ i.brainSm }}Ask About This"
      <button onMouseDown="{{ noteSel }}" style-hover="background:var(--hover-bg)">
        style: height:26px;padding:0 9px;border-radius:6px;border:none;background:transparent;color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap
        "{{ i.noteSm }}Make a Note"
  <sc-if value="{{ toast.show }}">
    <div>
      style: position:absolute;left:50%;bottom:24px;transform:translateX(-50%);z-index:11;display:inline-flex;align-items:center;gap:7px;height:30px;padding:0 13px 0 10px;border-radius:999px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1 var(--font-system);white-space:nowrap;animation:{{ anim }}
      <span>
        style: display:flex;color:var(--success)
        "{{ i.check }}"
      "{{ toast.text }}"
```
