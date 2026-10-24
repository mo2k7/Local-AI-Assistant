# Notes drawer (variant b) — exact anatomy

Surface 08. Generated mechanically from `design/components/NotesPanel.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see NotesPanel.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes npIn{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes npFlip{from{opacity:0;transform:scale(.97)}to{opacity:1;transform:none}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}">
  style: position:relative;width:1080px;height:700px;pointer-events:none;font-family:var(--font-system);color:var(--fg-1);text-align:left
  <sc-if value="{{ showHandle }}">
    <button onClick="{{ openDrawer }}" title="Notes ⌘⌥N">
      style: position:absolute;left:606px;top:280px;width:34px;padding:12px 0;border-radius:10px 0 0 10px;border:0.5px solid var(--glass-stroke);border-right:none;background:var(--input-bg);box-shadow:var(--depth-surface-shadow);color:var(--fg-1);display:flex;flex-direction:column;align-items:center;gap:8px;cursor:pointer;pointer-events:auto
      "{{ i.note }}"
      <span>
        style: writing-mode:vertical-rl;transform:rotate(180deg);font:600 11.5px/1 var(--font-system)
        "Notes"
      <span>
        style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2)
        "{{ count }}"
  <div onMouseEnter="{{ hoverOn }}" onMouseLeave="{{ hoverOff }}">
    style: position:absolute;left:{{ g.l }};top:22px;width:{{ g.w }};height:656px;border-radius:16px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;transform:{{ g.tf }};opacity:{{ g.op }};pointer-events:{{ g.pe }};transition:{{ g.tr }};box-sizing:border-box
    <div>
      style: display:flex;align-items:center;gap:8px;height:48px;padding:0 8px 0 14px;flex:none
      <span>
        style: font:600 14px/1 var(--font-system)
        "Notes"
      <span>
        style: font:500 11.5px/1 var(--font-system);color:var(--fg-2)
        "{{ countLabel }}"
      <span>
        style: flex:1
      <div>
        style: display:flex;align-items:center;gap:6px;width:{{ g.searchW }};height:26px;padding:0 8px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke);box-sizing:border-box
        <span>
          style: display:flex;color:var(--fg-2)
          "{{ i.search }}"
        <input value="{{ q }}" onChange="{{ onQ }}" placeholder="Search notes">
          style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 12.5px/1 var(--font-system);color:var(--fg-1);padding:0
      <button onClick="{{ closeDrawer }}" title="Close ⌘⌥N" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent);color:var(--fg-1)">
        style: width:26px;height:26px;border-radius:7px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
        "{{ i.side }}"
    <div>
      style: display:flex;gap:5px;padding:0 14px 10px;flex:none;overflow:hidden;flex-wrap:wrap;max-height:62px
      <sc-for list="{{ tags }}" as="t" hint-placeholder-count="6">
        <button onClick="{{ t.on }}">
          style: height:22px;padding:0 8px;border-radius:999px;border:0.5px solid {{ t.bd }};background:{{ t.bg }};color:{{ t.fg }};font:500 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
          "{{ t.label }}"
    <div>
      style: height:0.5px;background:var(--glass-stroke);flex:none
    <div ref="{{ bodyRef }}">
      style: flex:1;min-height:0;display:{{ g.disp }};grid-template-columns:{{ g.cols }};grid-template-rows:{{ g.rows }};overflow-y:{{ g.bodyOv }};align-content:start
      <div>
        style: grid-column:1;grid-row:1;min-height:0;overflow-y:{{ g.listOv }};display:{{ g.listDisp }};flex-direction:column;gap:{{ g.listGap }};padding:{{ g.listPad }};border-right:{{ g.listBd }};box-sizing:border-box
        <sc-for list="{{ rowsA }}" as="r" hint-placeholder-count="8">
          <div>
            style: display:flex;flex-direction:column
            <sc-if value="{{ r.isHead }}">
              <div>
                style: display:flex;align-items:baseline;justify-content:space-between;padding:{{ r.hp }};font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
                <span>
                  style: display:flex;align-items:center;gap:5px
                  "{{ r.icon }}{{ r.label }}"
                <span>
                  style: text-transform:none;letter-spacing:0;font-weight:500;font-size:11px
                  "{{ r.n }}"
            <sc-if value="{{ r.isRow }}">
              <div draggable="true" onDragStart="{{ r.dragStart }}" onDragEnd="{{ dragEnd }}" onDragOver="{{ r.dragOver }}" onDrop="{{ r.drop }}" onClick="{{ r.pick }}" style-hover="background:{{ r.hov }}">
                style: display:flex;align-items:flex-start;gap:9px;padding:{{ r.pad }};border-radius:{{ r.rad }};border:{{ r.bd }};background:{{ r.bg }};box-shadow:{{ r.sh }};cursor:pointer;position:relative
                <sc-if value="{{ r.dropMark }}">
                  <span>
                    style: position:absolute;left:8px;right:8px;top:-2px;height:2px;border-radius:1px;background:var(--primary-blue)
                <span>
                  style: width:26px;height:26px;border-radius:7px;display:grid;place-items:center;flex:none;background:{{ r.tileBg }};color:{{ r.tileFg }}
                  "{{ r.icon }}"
                <span>
                  style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                  <span>
                    style: display:flex;align-items:center;gap:5px;min-width:0
                    <span>
                      style: font:600 12.5px/1.25 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                      "{{ r.title }}"
                    <sc-if value="{{ r.pinned }}">
                      <span>
                        style: display:flex;color:var(--fg-2);flex:none
                        "{{ xs.pin }}"
                  <span>
                    style: font:400 11px/1.25 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                    "{{ r.sub }}"
                  <sc-if value="{{ r.hasPrev }}">
                    <span>
                      style: font:400 12px/1.45 var(--font-system);color:var(--fg-1);display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;margin-top:3px
                      "{{ r.prev }}"
        <sc-if value="{{ noResults }}">
          <div>
            style: padding:24px 12px;font:400 12.5px/1.45 var(--font-system);color:var(--fg-2);text-align:center
            "No notes match. Clear the search or tag."
      <sc-if value="{{ hasReader }}">
        <div ref="{{ readerRef }}">
          style: grid-column:{{ g.rc }};grid-row:{{ g.rr }};min-height:0;overflow-y:{{ g.readOv }};margin:{{ g.readM }};border-radius:{{ g.readR }};border:{{ g.readBd }};background:{{ g.readBg }};box-shadow:{{ g.readSh }};box-sizing:border-box;animation:{{ anim }}
          <div>
            style: padding:{{ g.readPad }};display:flex;flex-direction:column;gap:12px
            <div>
              style: display:flex;align-items:center;gap:6px
              <sc-if value="{{ showBack }}">
                <button onClick="{{ back }}">
                  style: display:inline-flex;align-items:center;gap:3px;height:24px;padding:0 8px 0 5px;border-radius:7px;border:none;background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                  "{{ xs.chevLeft }}{{ backLabel }}"
              <span>
                style: display:inline-flex;align-items:center;gap:5px;height:22px;padding:0 8px;border-radius:999px;background:{{ rd.tileBg }};color:{{ rd.tileFg }};font:600 11px/1 var(--font-system);white-space:nowrap
                "{{ rd.iconSm }}{{ rd.typeLabel }}"
              <span>
                style: flex:1
              <button onClick="{{ rd.togglePin }}" title="{{ rd.pinTip }}">
                style: height:26px;padding:0 9px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:{{ rd.pinBg }};color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap
                "{{ xs.pin }}{{ rd.pinText }}"
              <button onClick="{{ rd.ask }}" title="Ask the agent about this note">
                style: height:26px;padding:0 9px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;gap:5px;white-space:nowrap
                "{{ xs.brain }}{{ rd.askText }}"
            <div>
              style: font:700 19px/1.25 var(--font-system);letter-spacing:-0.3px;text-wrap:pretty
              "{{ rd.title }}"
            <div>
              style: display:flex;flex-wrap:wrap;align-items:center;gap:6px;font:400 11.5px/1.3 var(--font-system);color:var(--fg-2)
              <span>
                style: display:inline-flex;align-items:center;gap:4px
                "{{ xs.folder }}{{ rd.group }}"
              <span>
                "·"
              <span>
                "{{ rd.updated }}"
              <sc-for list="{{ rd.tags }}" as="tg">
                <span>
                  style: height:18px;padding:0 6px;border-radius:999px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);display:inline-flex;align-items:center;color:var(--fg-1)
                  "{{ tg }}"
            <button onClick="{{ rd.openTask }}" style-hover="color:var(--fg-1);background:var(--hover-bg)">
              style: align-self:flex-start;display:inline-flex;align-items:center;gap:6px;height:24px;padding:0 8px;border-radius:7px;border:0.5px solid var(--glass-stroke);background:transparent;color:var(--fg-2);font:500 11.5px/1 var(--font-system);cursor:pointer;max-width:100%
              "{{ xs.link }}"
              <span>
                style: white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                "From: {{ rd.from }}"
            <div>
              style: height:0.5px;background:var(--glass-stroke)
            <sc-for list="{{ rd.blocks }}" as="b" hint-placeholder-count="4">
              <div>
                style: display:flex;flex-direction:column
                <sc-if value="{{ b.isH }}">
                  <div>
                    style: font:600 13.5px/1.3 var(--font-system);padding-top:4px
                    "{{ b.text }}"
                <sc-if value="{{ b.isP }}">
                  <div>
                    style: font:400 13px/1.55 var(--font-system);text-wrap:pretty
                    "{{ b.text }}"
                <sc-if value="{{ b.isQ }}">
                  <div>
                    style: display:flex;gap:8px;padding:9px 11px;border-radius:9px;background:color-mix(in srgb,var(--primary-blue) 9%,transparent);font:400 12.5px/1.45 var(--font-system);text-wrap:pretty
                    <span>
                      style: display:flex;padding-top:1px;color:color-mix(in srgb,var(--primary-blue) 80%,var(--fg-1))
                      "{{ xs.brain }}"
                    <span>
                      "{{ b.text }}"
                <sc-if value="{{ b.isUl }}">
                  <div>
                    style: display:flex;flex-direction:column;gap:7px
                    <sc-for list="{{ b.items }}" as="li">
                      <div>
                        style: display:grid;grid-template-columns:14px minmax(0,1fr);font:400 13px/1.5 var(--font-system)
                        <span>
                          style: color:var(--fg-2)
                          "•"
                        <span>
                          style: text-wrap:pretty
                          "{{ li }}"
                <sc-if value="{{ b.isTable }}">
                  <div>
                    style: border-radius:9px;border:0.5px solid var(--glass-stroke);overflow:hidden
                    <sc-for list="{{ b.trs }}" as="tr">
                      <div>
                        style: display:grid;grid-template-columns:{{ b.cols }};border-top:{{ tr.bt }};background:{{ tr.bg }}
                        <sc-for list="{{ tr.cells }}" as="td">
                          <span>
                            style: padding:7px 9px;font:{{ td.f }};color:{{ td.fg }};text-wrap:pretty
                            "{{ td.t }}"
                <sc-if value="{{ b.isTl }}">
                  <div>
                    style: display:flex;flex-direction:column
                    <sc-for list="{{ b.items }}" as="e">
                      <div>
                        style: display:grid;grid-template-columns:52px 16px minmax(0,1fr);align-items:start;min-height:34px
                        <span>
                          style: font:500 11.5px/1.3 var(--font-mono);color:var(--fg-2);padding-top:1px
                          "{{ e.when }}"
                        <span>
                          style: position:relative;height:100%
                          <span>
                            style: position:absolute;left:5px;top:0;bottom:0;border-left:1px solid var(--glass-stroke)
                          <span>
                            style: position:absolute;left:1px;top:3px;width:9px;height:9px;border-radius:50%;background:{{ e.dot }};border:1.5px solid {{ e.ring }};box-sizing:border-box
                        <span>
                          style: display:flex;align-items:center;gap:6px;flex-wrap:wrap;font:{{ e.f }};color:{{ e.fg }};padding-bottom:10px
                          "{{ e.what }}"
                          <sc-if value="{{ e.hasTag }}">
                            <span>
                              style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ e.tagBg }};color:{{ e.tagFg }}
                              "{{ e.tag }}"
                <sc-if value="{{ b.isFx }}">
                  <div>
                    style: display:flex;flex-direction:column;border-radius:9px;border:0.5px solid var(--glass-stroke);overflow:hidden
                    <sc-for list="{{ b.items }}" as="fx">
                      <div>
                        style: display:flex;flex-direction:column;gap:4px;padding:9px 11px;border-top:{{ fx.bt }}
                        <div>
                          style: display:flex;align-items:baseline;justify-content:space-between;gap:8px
                          <span>
                            style: font:600 11px/1.2 var(--font-system);color:var(--fg-2)
                            "{{ fx.name }}"
                          <span>
                            style: font:400 11px/1.2 var(--font-system);color:var(--fg-2);text-align:right
                            "{{ fx.note }}"
                        <span>
                          style: font:500 15px/1.3 var(--font-mono);letter-spacing:-0.2px;user-select:text
                          "{{ fx.expr }}"
                <sc-if value="{{ b.isKv }}">
                  <div>
                    style: display:flex;flex-direction:column;gap:2px
                    <sc-for list="{{ b.items }}" as="kv">
                      <div>
                        style: display:grid;grid-template-columns:minmax(0,1.15fr) minmax(0,1fr);gap:10px;align-items:baseline;padding:5px 8px;border-radius:6px;background:{{ kv.bg }}
                        <span>
                          style: font:500 12px/1.4 var(--font-mono);overflow-wrap:anywhere;user-select:text
                          "{{ kv.k }}"
                        <span>
                          style: font:400 12px/1.4 var(--font-system);color:var(--fg-2)
                          "{{ kv.v }}"
                <sc-if value="{{ b.isCards }}">
                  <div>
                    style: display:flex;flex-direction:column;gap:10px
                    <div>
                      style: display:flex;align-items:center;gap:8px
                      <div>
                        style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent)
                        <sc-for list="{{ fc.modes }}" as="m">
                          <button onClick="{{ m.on }}">
                            style: height:24px;padding:0 10px;border-radius:6px;border:none;background:{{ m.bg }};box-shadow:{{ m.sh }};color:{{ m.fg }};font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
                            "{{ m.label }}"
                      <span>
                        style: flex:1
                      <span>
                        style: font:500 11.5px/1 var(--font-mono);color:var(--fg-2)
                        "{{ fc.progress }}"
                    <sc-if value="{{ fc.showCard }}">
                      <button onClick="{{ fc.flip }}">
                        style: position:relative;min-height:156px;border-radius:12px;border:1px solid {{ fc.edge }};background:var(--card-bg);box-shadow:var(--depth-surface-shadow);padding:16px 18px;display:flex;flex-direction:column;justify-content:center;gap:8px;cursor:pointer;text-align:left;color:var(--fg-1);font-family:var(--font-system)
                        <span>
                          style: position:absolute;left:14px;top:12px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:{{ fc.labelFg }}
                          "{{ fc.label }}"
                        <sc-if value="{{ fc.front }}">
                          <span>
                            style: font:600 16px/1.4 var(--font-system);text-wrap:pretty;animation:{{ flipAnim }}
                            "{{ fc.q }}"
                        <sc-if value="{{ fc.back }}">
                          <span>
                            style: display:flex;flex-direction:column;gap:6px;animation:{{ flipAnim }}
                            <span>
                              style: font:400 12px/1.35 var(--font-system);color:var(--fg-2)
                              "{{ fc.q }}"
                            <span>
                              style: font:600 16px/1.4 var(--font-system);color:color-mix(in srgb,var(--status-streaming) 70%,var(--fg-1));text-wrap:pretty
                              "{{ fc.a }}"
                        <span>
                          style: position:absolute;right:14px;bottom:10px;font:400 10.5px/1 var(--font-system);color:var(--fg-3)
                          "{{ fc.hint }}"
                    <sc-if value="{{ fc.showDone }}">
                      <div>
                        style: min-height:156px;border-radius:12px;border:0.5px solid var(--glass-stroke);background:var(--card-bg);display:flex;flex-direction:column;align-items:center;justify-content:center;gap:6px;text-align:center;padding:16px;box-sizing:border-box;animation:{{ flipAnim }}
                        <span>
                          style: font:700 28px/1 var(--font-system);letter-spacing:-0.5px
                          "{{ fc.score }}"
                        <span>
                          style: font:400 12.5px/1.4 var(--font-system);color:var(--fg-2)
                          "{{ fc.scoreNote }}"
                    <div>
                      style: display:grid;grid-template-columns:{{ fc.btnCols }};gap:6px
                      <sc-for list="{{ fc.btns }}" as="bt">
                        <button onClick="{{ bt.run }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
                          style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:6px;opacity:{{ bt.op }}
                          "{{ bt.icon }}{{ bt.label }}"
                          <span>
                            style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2)
                            "{{ bt.kbd }}"
      <sc-if value="{{ hasAfter }}">
        <div>
          style: grid-column:1;grid-row:3;display:flex;flex-direction:column;gap:{{ g.listGap }};padding:6px 10px 12px
          <sc-for list="{{ rowsB }}" as="r" hint-placeholder-count="4">
            <div>
              style: display:flex;flex-direction:column
              <sc-if value="{{ r.isHead }}">
                <div>
                  style: display:flex;align-items:baseline;justify-content:space-between;padding:{{ r.hp }};font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
                  <span>
                    style: display:flex;align-items:center;gap:5px
                    "{{ r.icon }}{{ r.label }}"
                  <span>
                    style: text-transform:none;letter-spacing:0;font-weight:500;font-size:11px
                    "{{ r.n }}"
              <sc-if value="{{ r.isRow }}">
                <div draggable="true" onDragStart="{{ r.dragStart }}" onDragEnd="{{ dragEnd }}" onDragOver="{{ r.dragOver }}" onDrop="{{ r.drop }}" onClick="{{ r.pick }}" style-hover="background:{{ r.hov }}">
                  style: display:flex;align-items:flex-start;gap:9px;padding:{{ r.pad }};border-radius:{{ r.rad }};border:{{ r.bd }};background:{{ r.bg }};box-shadow:{{ r.sh }};cursor:pointer;position:relative
                  <sc-if value="{{ r.dropMark }}">
                    <span>
                      style: position:absolute;left:8px;right:8px;top:-2px;height:2px;border-radius:1px;background:var(--primary-blue)
                  <span>
                    style: width:26px;height:26px;border-radius:7px;display:grid;place-items:center;flex:none;background:{{ r.tileBg }};color:{{ r.tileFg }}
                    "{{ r.icon }}"
                  <span>
                    style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
                    <span>
                      style: display:flex;align-items:center;gap:5px;min-width:0
                      <span>
                        style: font:600 12.5px/1.25 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                        "{{ r.title }}"
                      <sc-if value="{{ r.pinned }}">
                        <span>
                          style: display:flex;color:var(--fg-2);flex:none
                          "{{ xs.pin }}"
                    <span>
                      style: font:400 11px/1.25 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                      "{{ r.sub }}"
                    <sc-if value="{{ r.hasPrev }}">
                      <span>
                        style: font:400 12px/1.45 var(--font-system);color:var(--fg-1);display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;margin-top:3px
                        "{{ r.prev }}"
  <sc-if value="{{ toast.show }}">
    <div>
      style: position:absolute;left:{{ toast.l }};bottom:44px;transform:translateX(-50%);display:inline-flex;align-items:center;gap:7px;height:30px;padding:0 13px 0 10px;border-radius:999px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);font:500 12.5px/1 var(--font-system);white-space:nowrap;animation:{{ anim }}
      <span>
        style: display:flex;color:var(--success)
        "{{ i.check }}"
      "{{ toast.text }}"
```
