# Plan review (variant b) — exact anatomy

Surface 04. Generated mechanically from `design/components/PlanReview.dc.html`. Every `style:` line is the verbatim inline CSS from the prototype; `{{ x }}` holes are runtime values computed in the logic (see PlanReview.logic.md). `<sc-if value>` = conditional, `<sc-for list as>` = repeat. CSS px = SwiftUI pt 1:1.

```text
<helmet>
  <link rel="stylesheet" href="colors_and_type.css">
  <style>
    @keyframes prSpin{to{transform:rotate(360deg)}} @keyframes prRise{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}} @keyframes prFade{from{opacity:0}to{opacity:1}} input::placeholder{color:var(--fg-3)}
<div ref="{{ rootRef }}">
  style: width:1100px;height:720px;border-radius:12px;background:linear-gradient(135deg,var(--glass-highlight),rgba(255,255,255,0) 50%),var(--panel-bg);backdrop-filter:blur(30px) saturate(180%);-webkit-backdrop-filter:blur(30px) saturate(180%);border:0.5px solid var(--glass-stroke);box-shadow:var(--depth-base-shadow);display:flex;flex-direction:column;overflow:hidden;position:relative;font-family:var(--font-system);color:var(--fg-1);text-align:left;box-sizing:border-box
  <div>
    style: display:flex;align-items:center;gap:12px;height:52px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke);overflow:hidden
    <div>
      style: display:flex;gap:8px;flex:none
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FF5F57;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#FEBC2E;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
      <span>
        style: width:12px;height:12px;border-radius:50%;background:#28C840;box-shadow:inset 0 0 0 0.5px rgba(0,0,0,.15)
    <div>
      style: display:flex;flex-direction:column;gap:2px;min-width:0;flex:0 1 auto;overflow:hidden
      <div>
        style: font:600 14px/1.2 var(--font-system);white-space:nowrap
        "Organize School folder"
      <div>
        style: font:500 11.5px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap
        "Plan · proposed 2 min ago"
    <div>
      style: display:flex;align-items:center;gap:2px;margin-left:2px;flex:none
      <sc-for list="{{ steps }}" as="st" hint-placeholder-count="5">
        <div>
          style: display:flex;align-items:center;gap:4px
          <span>
            style: display:inline-flex;align-items:center;gap:5px;height:22px;padding:0 7px;border-radius:999px;background:{{ st.bg }};color:{{ st.fg }};font:600 11.5px/1 var(--font-system);white-space:nowrap
            "{{ st.icon }}{{ st.label }}"
          <sc-if value="{{ st.sep }}">
            <span>
              style: width:6px;height:1px;background:var(--glass-stroke)
    <span>
      style: flex:1
    <div>
      style: display:flex;gap:2px;padding:2px;border-radius:8px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);flex:none
      <sc-for list="{{ views }}" as="vw" hint-placeholder-count="2">
        <button onClick="{{ vw.on }}">
          style: height:24px;padding:0 10px;border-radius:6px;border:none;background:{{ vw.bg }};box-shadow:{{ vw.sh }};color:{{ vw.fg }};font:600 12px/1 var(--font-system);display:flex;align-items:center;gap:5px;cursor:pointer;white-space:nowrap
          "{{ vw.icon }}{{ vw.label }}"
    <div>
      style: display:flex;align-items:center;gap:6px;flex:0 1 170px;min-width:110px;height:28px;padding:0 8px;border-radius:7px;background:color-mix(in srgb,var(--fg-1) 6%,transparent);border:0.5px solid var(--glass-stroke);box-sizing:border-box
      <span>
        style: display:flex;color:var(--fg-2)
        "{{ s.search }}"
      <input value="{{ q }}" onChange="{{ onQ }}" placeholder="Filter by name">
        style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 12.5px/1 var(--font-system);color:var(--fg-1);padding:0
  <div>
    style: display:flex;align-items:center;gap:6px;height:40px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke)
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
    <sc-if value="{{ showExpand }}">
      <button onClick="{{ expandAll }}">
        style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 6%,transparent);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap
        "{{ expandLabel }}"
  <sc-if value="{{ banner.show }}">
    <div>
      style: display:flex;align-items:center;gap:9px;min-height:36px;padding:6px 10px 6px 14px;flex:none;background:{{ banner.bg }};border-bottom:0.5px solid var(--glass-stroke);font:500 12.5px/1.4 var(--font-system);box-sizing:border-box;animation:{{ anim }}
      <span>
        style: display:flex;color:{{ banner.tone }}
        "{{ banner.icon }}"
      <span>
        style: flex:1;min-width:0;text-wrap:pretty
        "{{ banner.text }}"
      <sc-if value="{{ banner.undo }}">
        <button onClick="{{ undoRev }}">
          style: height:24px;padding:0 9px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:var(--input-bg);color:var(--fg-1);font:600 11.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:inline-flex;align-items:center;gap:5px
          "{{ xs.undo }}Undo Revision"
      <button onClick="{{ closeBanner }}" title="Dismiss">
        style: width:22px;height:22px;border-radius:6px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0
        "{{ xs.x }}"
  <div>
    style: flex:1;min-height:0;display:flex
    <sc-if value="{{ showSide }}">
      <div>
        style: width:{{ sideW }};flex:none;border-right:0.5px solid var(--glass-stroke);overflow-y:auto;padding:8px 8px 12px;box-sizing:border-box;display:flex;flex-direction:column;gap:1px
        <div>
          style: display:flex;align-items:baseline;justify-content:space-between;padding:6px 8px 6px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
          <span>
            "{{ sideTitle }}"
          <span>
            style: text-transform:none;letter-spacing:0;font-weight:500;font-size:11px
            "{{ sideNote }}"
        <sc-for list="{{ side }}" as="g" hint-placeholder-count="7">
          <div onClick="{{ g.pick }}" onDoubleClick="{{ g.startEdit }}" onDragOver="{{ g.dragOver }}" onDrop="{{ g.drop }}">
            style: display:flex;align-items:center;gap:8px;min-height:32px;padding:4px 8px;border-radius:7px;background:{{ g.bg }};box-shadow:{{ g.ol }};cursor:pointer;box-sizing:border-box
            <sc-if value="{{ g.hasCb }}">
              <span onClick="{{ g.toggle }}">
                style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;flex:none;background:{{ g.cb.bg }};border:1px solid {{ g.cb.bd }}
                "{{ g.cb.icon }}"
            <sc-if value="{{ g.hasStatus }}">
              <span>
                style: width:14px;display:flex;justify-content:center;color:{{ g.stTone }};flex:none
                "{{ g.stIcon }}"
            <span>
              style: display:flex;color:{{ g.tone }};flex:none
              "{{ g.icon }}"
            <sc-if value="{{ g.editing }}">
              <input ref="{{ editRef }}" value="{{ editVal }}" onChange="{{ onEditVal }}" onKeyDown="{{ onEditKey }}" onBlur="{{ commitEdit }}">
                style: flex:1;min-width:0;height:22px;border-radius:5px;border:1px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);background:var(--input-bg);color:var(--fg-1);font:500 12.5px/1 var(--font-system);padding:0 6px;outline:none;box-sizing:border-box
            <sc-if value="{{ g.notEditing }}">
              <span>
                style: flex:1;min-width:0;display:flex;flex-direction:column;gap:2px
                <span>
                  style: font:500 12.5px/1.25 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                  "{{ g.label }}"
                <sc-if value="{{ g.hasSub }}">
                  <span>
                    style: font:400 11px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                    "{{ g.sub }}"
            <span>
              style: font:500 11px/1 var(--font-mono);color:var(--fg-2);flex:none
              "{{ g.n }}"
        <div>
          style: margin-top:auto;padding:14px 8px 0;font:400 11.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
          "{{ sideFoot }}"
    <div>
      style: flex:1;min-width:0;display:flex;flex-direction:column
      <sc-if value="{{ isC }}">
        <div>
          style: display:flex;align-items:center;gap:12px;min-height:60px;padding:10px 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke);box-sizing:border-box
          <span>
            style: width:30px;height:30px;border-radius:8px;display:grid;place-items:center;flex:none;background:{{ cg.tileBg }};color:{{ cg.tone }}
            "{{ cg.icon }}"
          <div>
            style: flex:1;min-width:0;display:flex;flex-direction:column;gap:3px
            <div>
              style: display:flex;align-items:center;gap:6px;min-width:0;font:600 15px/1.2 var(--font-system)
              <span>
                style: color:var(--fg-2);font-weight:400;white-space:nowrap
                "{{ cg.path }}"
              <sc-if value="{{ cg.editing }}">
                <input ref="{{ editRef }}" value="{{ editVal }}" onChange="{{ onEditVal }}" onKeyDown="{{ onEditKey }}" onBlur="{{ commitEdit }}">
                  style: flex:1;min-width:0;max-width:340px;height:24px;border-radius:5px;border:1px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);background:var(--input-bg);color:var(--fg-1);font:600 14px/1 var(--font-system);padding:0 6px;outline:none;box-sizing:border-box
              <sc-if value="{{ cg.notEditing }}">
                <span>
                  style: white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                  "{{ cg.label }}"
                <sc-if value="{{ cg.canEdit }}">
                  <button onClick="{{ cg.startEdit }}" title="Rename folder" style-hover="background:color-mix(in srgb,var(--fg-1) 8%,transparent)">
                    style: width:22px;height:22px;border-radius:5px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                    "{{ s.pencil }}"
            <div>
              style: font:400 12px/1.3 var(--font-system);color:var(--fg-2)
              "{{ cg.summary }}"
          <sc-if value="{{ cg.hasStatus }}">
            <span>
              style: display:inline-flex;align-items:center;gap:5px;height:22px;padding:0 8px;border-radius:999px;background:{{ cg.stBg }};color:{{ cg.stFg }};font:600 11px/1 var(--font-system);white-space:nowrap
              "{{ cg.stIcon }}{{ cg.status }}"
          <button onClick="{{ skipGroup }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
            style: width:132px;height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:6px
            "{{ s.minus }}Skip Folder"
          <button onClick="{{ approveGroup }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
            style: width:132px;height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:6px
            "{{ s.check }}Approve Folder"
      <sc-if value="{{ showDiff }}">
        <div>
          style: display:grid;grid-template-columns:36px minmax(0,1fr) 28px minmax(0,1.2fr) 70px;align-items:center;height:30px;padding-right:14px;flex:none;border-bottom:0.5px solid var(--glass-stroke);font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
          <span>
            style: display:flex;justify-content:center
            <span onClick="{{ allToggle }}">
              style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;background:{{ allCb.bg }};border:1px solid {{ allCb.bd }}
              "{{ allCb.icon }}"
          <span>
            "Before"
            <span>
              style: text-transform:none;letter-spacing:0;font:400 11px/1 var(--font-mono)
              "~/Documents/School"
          <span>
          <span>
            "After"
          <span>
            style: text-align:right
            "Size"
        <div ref="{{ listRef }}" tabIndex="0" onKeyDown="{{ onListKey }}">
          style: flex:1;min-height:0;overflow-y:auto;outline:none;padding-bottom:12px;position:relative
          <sc-for list="{{ drows }}" as="r" hint-placeholder-count="14">
            <div>
              style: display:flex;flex-direction:column
              <sc-if value="{{ r.isGroup }}">
                <div onDragOver="{{ r.dragOver }}" onDrop="{{ r.drop }}">
                  style: display:grid;grid-template-columns:36px minmax(0,1fr) auto;align-items:center;height:36px;padding-right:14px;background:var(--input-bg);box-shadow:{{ r.ol }};border-bottom:0.5px solid var(--glass-stroke);position:sticky;top:0;z-index:2
                  <span>
                    style: display:flex;justify-content:center
                    <span onClick="{{ r.toggle }}">
                      style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;background:{{ r.cb.bg }};border:1px solid {{ r.cb.bd }}
                      "{{ r.cb.icon }}"
                  <div>
                    style: display:flex;align-items:center;gap:7px;min-width:0
                    <button onClick="{{ r.toggleOpen }}">
                      style: width:18px;height:18px;border-radius:4px;border:none;background:transparent;color:var(--fg-2);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                      "{{ r.chev }}"
                    <span>
                      style: display:flex;color:{{ r.tone }};flex:none
                      "{{ r.icon }}"
                    <sc-if value="{{ r.editing }}">
                      <input ref="{{ editRef }}" value="{{ editVal }}" onChange="{{ onEditVal }}" onKeyDown="{{ onEditKey }}" onBlur="{{ commitEdit }}">
                        style: flex:1;min-width:0;max-width:360px;height:24px;border-radius:5px;border:1px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);background:var(--input-bg);color:var(--fg-1);font:600 13px/1 var(--font-system);padding:0 6px;outline:none;box-sizing:border-box
                    <sc-if value="{{ r.notEditing }}">
                      <span onClick="{{ r.toggleOpen }}">
                        style: min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font:600 13px/1.2 var(--font-system);cursor:pointer
                        <span>
                          style: color:var(--fg-2);font-weight:400
                          "{{ r.path }}"
                        "{{ r.label }}"
                      <sc-if value="{{ r.canEdit }}">
                        <button onClick="{{ r.startEdit }}" title="Rename folder" style-hover="color:var(--fg-1);background:color-mix(in srgb,var(--fg-1) 8%,transparent)">
                          style: width:22px;height:22px;border-radius:5px;border:none;background:transparent;color:var(--fg-3);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                          "{{ xs.pencil }}"
                      <sc-if value="{{ r.hasTag }}">
                        <span>
                          style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ r.tagBg }};color:{{ r.tagFg }};white-space:nowrap;flex:none
                          "{{ r.tag }}"
                  <span>
                    style: font:500 11.5px/1 var(--font-system);color:var(--fg-2);white-space:nowrap
                    "{{ r.summary }}"
              <sc-if value="{{ r.isItem }}">
                <div data-id="{{ r.id }}" draggable="true" onDragStart="{{ r.dragStart }}" onDragEnd="{{ dragEnd }}" onDragOver="{{ r.dragOver }}" onDrop="{{ r.drop }}" onClick="{{ r.select }}" onDoubleClick="{{ r.startEdit }}">
                  style: display:grid;grid-template-columns:36px minmax(0,1fr) 28px minmax(0,1.2fr) 70px;align-items:center;min-height:30px;padding-right:14px;background:{{ r.bg }};opacity:{{ r.op }};cursor:grab;border-bottom:0.5px solid color-mix(in srgb,var(--glass-stroke) 45%,transparent)
                  <span>
                    style: display:flex;justify-content:center
                    <span onClick="{{ r.toggle }}">
                      style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;background:{{ r.cb.bg }};border:1px solid {{ r.cb.bd }}
                      "{{ r.cb.icon }}"
                  <span title="{{ r.beforePath }}">
                    style: min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font:400 12.5px/1.3 var(--font-system);padding-right:8px
                    <span>
                      style: color:var(--fg-2)
                      "{{ r.beforeDir }}"
                    "{{ r.beforeName }}"
                  <span title="{{ r.opLabel }}">
                    style: display:flex;justify-content:center;color:{{ r.opTone }}
                    "{{ r.opIcon }}"
                  <span>
                    style: display:flex;align-items:center;gap:6px;min-width:0;padding-left:6px
                    <sc-if value="{{ r.editing }}">
                      <input ref="{{ editRef }}" value="{{ editVal }}" onChange="{{ onEditVal }}" onKeyDown="{{ onEditKey }}" onBlur="{{ commitEdit }}" onClick="{{ stop }}">
                        style: flex:1;min-width:0;height:22px;border-radius:5px;border:1px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);background:var(--input-bg);color:var(--fg-1);font:400 12.5px/1 var(--font-system);padding:0 6px;outline:none;box-sizing:border-box
                    <sc-if value="{{ r.notEditing }}">
                      <sc-if value="{{ r.hasDest }}">
                        <button onClick="{{ r.openMenu }}" title="Change folder" style-hover="color:var(--fg-1);background:color-mix(in srgb,var(--fg-1) 9%,transparent)">
                          style: display:inline-flex;align-items:center;gap:4px;height:20px;padding:0 5px 0 6px;border-radius:5px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 5%,transparent);color:var(--fg-2);font:500 11px/1 var(--font-system);cursor:pointer;white-space:nowrap;flex:none
                          "{{ r.dest }}{{ xs.chevDown }}"
                      <span>
                        style: min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font:400 12.5px/1.3 var(--font-system);color:{{ r.afterFg }}
                        "{{ r.afterName }}"
                      <sc-if value="{{ r.canEdit }}">
                        <button onClick="{{ r.startEdit }}" title="Rename (⏎)" style-hover="color:var(--fg-1);background:color-mix(in srgb,var(--fg-1) 8%,transparent)">
                          style: width:20px;height:20px;border-radius:5px;border:none;background:transparent;color:var(--fg-3);display:grid;place-items:center;cursor:pointer;padding:0;flex:none
                          "{{ xs.pencil }}"
                      <sc-if value="{{ r.hasTag }}">
                        <span>
                          style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ r.tagBg }};color:{{ r.tagFg }};white-space:nowrap;flex:none
                          "{{ r.tag }}"
                  <span>
                    style: text-align:right;font:400 11px/1 var(--font-mono);color:var(--fg-2);white-space:nowrap
                    "{{ r.size }}"
      <sc-if value="{{ showCompact }}">
        <div>
          style: display:flex;align-items:center;gap:10px;height:30px;padding:0 14px 0 12px;flex:none;border-bottom:0.5px solid var(--glass-stroke);font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
          <span onClick="{{ allToggle }}">
            style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;background:{{ allCb.bg }};border:1px solid {{ allCb.bd }}
            "{{ allCb.icon }}"
          <span>
            style: flex:1
            "{{ compactTitle }}"
          <span>
            style: text-transform:none;letter-spacing:0;font:500 11px/1 var(--font-system)
            "{{ compactNote }}"
        <div ref="{{ listRef }}" tabIndex="0" onKeyDown="{{ onListKey }}">
          style: flex:1;min-height:0;overflow-y:auto;outline:none;padding:4px 6px 12px
          <sc-for list="{{ crows }}" as="r" hint-placeholder-count="12">
            <div data-id="{{ r.id }}" draggable="true" onDragStart="{{ r.dragStart }}" onDragEnd="{{ dragEnd }}" onClick="{{ r.select }}" onDoubleClick="{{ r.startEdit }}">
              style: display:grid;grid-template-columns:20px 20px minmax(0,1fr) auto 60px;align-items:center;column-gap:8px;min-height:42px;padding:3px 8px 3px 6px;border-radius:7px;background:{{ r.bg }};opacity:{{ r.op }};cursor:grab;box-sizing:border-box
              <span onClick="{{ r.toggle }}">
                style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;background:{{ r.cb.bg }};border:1px solid {{ r.cb.bd }}
                "{{ r.cb.icon }}"
              <span title="{{ r.opLabel }}">
                style: display:flex;justify-content:center;color:{{ r.opTone }}
                "{{ r.opIcon }}"
              <span>
                style: display:flex;flex-direction:column;gap:3px;min-width:0
                <sc-if value="{{ r.editing }}">
                  <input ref="{{ editRef }}" value="{{ editVal }}" onChange="{{ onEditVal }}" onKeyDown="{{ onEditKey }}" onBlur="{{ commitEdit }}" onClick="{{ stop }}">
                    style: width:100%;height:22px;border-radius:5px;border:1px solid color-mix(in srgb,var(--primary-blue) 52%,transparent);background:var(--input-bg);color:var(--fg-1);font:500 12.5px/1 var(--font-system);padding:0 6px;outline:none;box-sizing:border-box
                <sc-if value="{{ r.notEditing }}">
                  <span>
                    style: display:flex;align-items:center;gap:6px;min-width:0
                    <span>
                      style: font:500 13px/1.2 var(--font-system);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;color:{{ r.afterFg }}
                      "{{ r.afterName }}"
                    <sc-if value="{{ r.hasTag }}">
                      <span>
                        style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ r.tagBg }};color:{{ r.tagFg }};white-space:nowrap;flex:none
                        "{{ r.tag }}"
                <span>
                  style: font:400 11.5px/1.2 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                  "{{ r.line2 }}"
              <sc-if value="{{ r.hasDest }}">
                <button onClick="{{ r.openMenu }}" title="Change folder" style-hover="color:var(--fg-1)">
                  style: display:inline-flex;align-items:center;gap:4px;height:22px;padding:0 6px 0 7px;border-radius:6px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 5%,transparent);color:var(--fg-2);font:500 11px/1 var(--font-system);cursor:pointer;white-space:nowrap;max-width:170px;overflow:hidden
                  "{{ r.dest }}{{ xs.chevDown }}"
              <sc-if value="{{ r.noDest }}">
                <span>
              <span>
                style: text-align:right;font:400 11px/1 var(--font-mono);color:var(--fg-2);white-space:nowrap
                "{{ r.size }}"
      <sc-if value="{{ showTrees }}">
        <div>
          style: flex:1;min-height:0;display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr)
          <sc-for list="{{ trees }}" as="t" hint-placeholder-count="2">
            <div>
              style: display:flex;flex-direction:column;min-height:0;border-right:{{ t.br }}
              <div>
                style: display:flex;align-items:center;gap:8px;height:30px;padding:0 14px;flex:none;border-bottom:0.5px solid var(--glass-stroke);font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);white-space:nowrap
                "{{ t.title }}"
                <span>
                  style: text-transform:none;letter-spacing:0;font:400 11px/1 var(--font-mono);overflow:hidden;text-overflow:ellipsis
                  "{{ t.sub }}"
              <div>
                style: flex:1;min-height:0;overflow-y:auto;padding:4px 6px 12px
                <sc-for list="{{ t.rows }}" as="r">
                  <div onClick="{{ r.click }}">
                    style: display:flex;align-items:center;gap:6px;height:26px;padding:0 8px 0 {{ r.pad }};border-radius:6px;background:{{ r.bg }};opacity:{{ r.op }};cursor:default;box-sizing:border-box
                    <span>
                      style: width:12px;display:flex;justify-content:center;color:var(--fg-2);flex:none
                      "{{ r.chev }}"
                    <sc-if value="{{ r.hasCb }}">
                      <span onClick="{{ r.toggle }}">
                        style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;cursor:pointer;flex:none;background:{{ r.cb.bg }};border:1px solid {{ r.cb.bd }}
                        "{{ r.cb.icon }}"
                    <span>
                      style: display:flex;color:{{ r.tone }};flex:none
                      "{{ r.icon }}"
                    <span>
                      style: flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:12.5px;line-height:1.2;font-weight:{{ r.w }};color:{{ r.fg }};text-decoration:{{ r.deco }}
                      "{{ r.name }}"
                    <sc-if value="{{ r.hasBadge }}">
                      <span>
                        style: font:600 10.5px/1 var(--font-system);padding:3px 6px;border-radius:999px;background:{{ r.bBg }};color:{{ r.bFg }};white-space:nowrap;flex:none
                        "{{ r.badge }}"
                    <sc-if value="{{ r.hasCount }}">
                      <span>
                        style: font:400 11px/1 var(--font-mono);color:var(--fg-2);flex:none
                        "{{ r.count }}"
      <sc-if value="{{ isEmpty }}">
        <div>
          style: flex:1;display:grid;place-items:center;font:400 13px/1.4 var(--font-system);color:var(--fg-2)
          "{{ emptyText }}"
    <sc-if value="{{ isB }}">
      <div>
        style: width:300px;flex:none;border-left:0.5px solid var(--glass-stroke);overflow-y:auto;box-sizing:border-box
        <sc-if value="{{ insp.show }}">
          <div>
            style: padding:14px;display:flex;flex-direction:column;gap:14px
            <div>
              style: display:flex;align-items:center;gap:8px
              <span>
                style: display:inline-flex;align-items:center;gap:5px;height:22px;padding:0 8px;border-radius:999px;background:{{ insp.opBg }};color:{{ insp.opFg }};font:600 11px/1 var(--font-system);white-space:nowrap
                "{{ insp.opIcon }}{{ insp.opLabel }}"
              <span>
                style: flex:1
              <label onClick="{{ insp.toggle }}">
                style: display:flex;align-items:center;gap:6px;font:500 12px/1 var(--font-system);cursor:pointer
                <span>
                  style: width:14px;height:14px;border-radius:4px;box-sizing:border-box;display:grid;place-items:center;color:#fff;background:{{ insp.cb.bg }};border:1px solid {{ insp.cb.bd }}
                  "{{ insp.cb.icon }}"
                "Include"
            <div>
              style: height:120px;border-radius:9px;border:0.5px solid var(--glass-stroke);background:repeating-linear-gradient(135deg,color-mix(in srgb,var(--fg-1) 4%,transparent) 0 8px,transparent 8px 16px);display:flex;align-items:flex-end;padding:8px;box-sizing:border-box
              <span>
                style: font:500 10.5px/1 var(--font-mono);color:var(--fg-2);padding:3px 6px;border-radius:4px;background:var(--input-bg)
                "{{ insp.thumb }}"
            <div>
              style: display:flex;flex-direction:column;gap:6px
              <div>
                style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
                "Name"
              <input value="{{ insp.name }}" onChange="{{ insp.onName }}" disabled="{{ insp.lock }}" style-focus="border-color:color-mix(in srgb,var(--primary-blue) 52%,transparent)">
                style: height:28px;border-radius:7px;border:1px solid var(--glass-stroke);background:var(--input-bg);color:var(--fg-1);font:400 13px/1 var(--font-system);padding:0 8px;outline:none;box-sizing:border-box
              <sc-if value="{{ insp.renamed }}">
                <div>
                  style: font:400 11.5px/1.35 var(--font-system);color:var(--fg-2)
                  "Was"
                  <span>
                    style: font-family:var(--font-mono);font-size:11px
                    "{{ insp.was }}"
            <div>
              style: display:flex;flex-direction:column;gap:6px
              <div>
                style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
                "Folder"
              <button onClick="{{ insp.openMenu }}">
                style: display:flex;align-items:center;gap:6px;height:28px;padding:0 8px;border-radius:7px;border:1px solid var(--glass-stroke);background:var(--input-bg);color:var(--fg-1);font:400 13px/1 var(--font-system);cursor:pointer;text-align:left
                <span>
                  style: display:flex;color:{{ insp.destTone }}
                  "{{ insp.destIcon }}"
                <span>
                  style: flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis
                  "{{ insp.dest }}"
                <span>
                  style: display:flex;color:var(--fg-2)
                  "{{ xs.chevDown }}"
            <div>
              style: display:grid;grid-template-columns:52px minmax(0,1fr);gap:6px 10px;font:400 11.5px/1.45 var(--font-mono)
              <span>
                style: font-family:var(--font-system);color:var(--fg-2)
                "Before"
              <span>
                style: overflow-wrap:anywhere
                "{{ insp.before }}"
              <span>
                style: font-family:var(--font-system);color:var(--fg-2)
                "After"
              <span>
                style: overflow-wrap:anywhere;color:{{ insp.afterFg }}
                "{{ insp.after }}"
            <div>
              style: display:flex;flex-direction:column;gap:6px
              <div>
                style: font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2)
                "Why"
              <div>
                style: font:400 12.5px/1.45 var(--font-system);text-wrap:pretty
                "{{ insp.why }}"
            <div>
              style: display:grid;grid-template-columns:70px minmax(0,1fr);gap:5px 10px;font:400 12px/1.35 var(--font-system)
              <sc-for list="{{ insp.facts }}" as="f">
                <span>
                  style: color:var(--fg-2)
                  "{{ f.k }}"
                <span>
                  "{{ f.v }}"
        <sc-if value="{{ insp.none }}">
          <div>
            style: padding:40px 20px;text-align:center;font:400 12.5px/1.45 var(--font-system);color:var(--fg-2)
            "Select a change to see where it comes from and where it goes."
  <div>
    style: flex:none;border-top:0.5px solid var(--glass-stroke);padding:9px 14px 12px;display:flex;flex-direction:column;gap:8px;position:relative
    <sc-if value="{{ showSugg }}">
      <div>
        style: position:absolute;left:14px;bottom:calc(100% + 4px);display:flex;gap:6px;padding:6px;border-radius:10px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);z-index:5;animation:{{ anim }}
        <sc-for list="{{ sugg }}" as="sg" hint-placeholder-count="2">
          <button onMouseDown="{{ sg.pick }}" style-hover="background:var(--hover-bg)">
            style: height:26px;padding:0 10px;border-radius:999px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 5%,transparent);color:var(--fg-1);font:500 12px/1 var(--font-system);cursor:pointer;white-space:nowrap
            "{{ sg.text }}"
    <div>
      style: display:flex;align-items:center;gap:10px;min-width:0
      <span>
        style: display:inline-flex;align-items:center;gap:5px;height:22px;padding:0 8px;border-radius:999px;background:{{ risk.bg }};color:{{ risk.fg }};font:600 11px/1 var(--font-system);white-space:nowrap;flex:none
        "{{ risk.icon }}{{ risk.label }}"
      <span>
        style: flex:1;min-width:0;font:400 12px/1.3 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
        "{{ risk.text }}"
      <span>
        style: font:500 12px/1 var(--font-system);white-space:nowrap;flex:none
        "{{ selSummary }}"
    <div>
      style: display:flex;align-items:center;gap:8px
      <div>
        style: flex:1;min-width:0;display:flex;align-items:center;gap:8px;height:34px;padding:0 4px 0 10px;border-radius:9px;background:var(--input-bg);border:1px solid {{ revStroke }};box-sizing:border-box
        <span>
          style: display:flex;color:var(--fg-2)
          "{{ revIcon }}"
        <input value="{{ rev }}" onChange="{{ onRev }}" onKeyDown="{{ onRevKey }}" onFocus="{{ revOn }}" onBlur="{{ revOff }}" disabled="{{ revising }}" placeholder="{{ revPh }}">
          style: flex:1;min-width:0;border:none;outline:none;background:transparent;font:400 13px/1 var(--font-system);color:var(--fg-1);padding:0
        <button onClick="{{ sendRev }}" title="Send to the agent">
          style: width:26px;height:26px;border-radius:50%;border:none;background:{{ revSendBg }};color:{{ revSendFg }};display:grid;place-items:center;cursor:pointer;padding:0;flex:none
          "{{ s.arrowUp }}"
      <button onClick="{{ cancelPlan }}" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
        style: width:200px;height:34px;border-radius:9px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 13px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:7px;flex:none
        "{{ s.x }}Cancel Plan"
      <button onClick="{{ approve }}" title="Return never approves" style-hover="background:color-mix(in srgb,var(--fg-1) 12%,transparent)">
        style: width:200px;height:34px;border-radius:9px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 13px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:7px;flex:none;opacity:{{ approveOp }}
        <span>
          style: display:flex;color:{{ approveTone }}
          "{{ approveIcon }}"
        "{{ approveLabel }}"
  <sc-if value="{{ menuOpen }}">
    <div onMouseDown="{{ closeMenu }}">
      style: position:absolute;inset:0;z-index:20
    <div>
      style: position:absolute;left:{{ menu.x }};top:{{ menu.y }};z-index:21;width:270px;max-height:340px;overflow-y:auto;border-radius:10px;background:var(--input-bg);backdrop-filter:blur(22px) saturate(180%);-webkit-backdrop-filter:blur(22px) saturate(180%);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow);padding:5px;box-sizing:border-box;animation:{{ anim }}
      <sc-for list="{{ menu.rows }}" as="m" hint-placeholder-count="8">
        <div>
          style: display:flex;flex-direction:column
          <sc-if value="{{ m.isHead }}">
            <div>
              style: padding:8px 8px 4px;font:600 10px/1 var(--font-system);letter-spacing:.5px;text-transform:uppercase;color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
              "{{ m.label }}"
          <sc-if value="{{ m.isItem }}">
            <button onMouseDown="{{ m.pick }}" style-hover="background:var(--hover-bg)">
              style: display:flex;align-items:center;gap:8px;height:28px;padding:0 8px;border-radius:6px;border:none;background:transparent;color:{{ m.fg }};font:500 12.5px/1 var(--font-system);cursor:pointer;text-align:left
              <span>
                style: width:12px;display:flex;color:var(--primary-blue)
                "{{ m.mark }}"
              <span>
                style: display:flex;color:{{ m.tone }}
                "{{ m.icon }}"
              "{{ m.label }}"
  <sc-if value="{{ sheet.show }}">
    <div>
      style: position:absolute;inset:0;z-index:30;background:color-mix(in srgb,var(--panel-bg) 62%,transparent);backdrop-filter:blur(3px);-webkit-backdrop-filter:blur(3px);display:grid;place-items:center;animation:{{ fade }}
      <div>
        style: width:400px;border-radius:14px;background:var(--input-bg);border:0.5px solid var(--depth-floating-stroke);box-shadow:var(--depth-floating-shadow),0 30px 60px rgba(0,0,0,.18);padding:22px;display:flex;flex-direction:column;gap:14px;box-sizing:border-box;animation:{{ anim }}
        <sc-if value="{{ sheet.isAuth }}">
          <div>
            style: display:flex;flex-direction:column;align-items:center;gap:12px;text-align:center
            <button onClick="{{ touch }}" title="Simulate Touch ID">
              style: width:64px;height:64px;border-radius:50%;border:1.5px solid color-mix(in srgb,var(--danger) 45%,transparent);background:color-mix(in srgb,var(--danger) 8%,transparent);color:color-mix(in srgb,var(--danger) 80%,var(--fg-1));display:grid;place-items:center;cursor:pointer;padding:0
              "{{ finger }}"
            <div>
              style: font:600 15px/1.3 var(--font-system)
              "{{ sheet.title }}"
            <div>
              style: font:400 12.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
              "{{ sheet.text }}"
            <div>
              style: font:400 11px/1.3 var(--font-system);color:var(--fg-3)
              "Prototype: click the fingerprint to simulate Touch ID."
          <div>
            style: display:grid;grid-template-columns:1fr 1fr;gap:8px
            <button onClick="{{ authCancel }}">
              style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer
              "Cancel"
            <button onClick="{{ touch }}">
              style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer
              "Use Password…"
        <sc-if value="{{ sheet.isApply }}">
          <div>
            style: display:flex;align-items:center;gap:10px
            <span>
              style: width:14px;height:14px;border-radius:50%;border:2px solid color-mix(in srgb,var(--primary-blue) 25%,transparent);border-top-color:var(--primary-blue);animation:{{ spinAnim }};box-sizing:border-box;flex:none
            <span>
              style: font:600 15px/1.3 var(--font-system)
              "Applying changes"
            <span>
              style: flex:1
            <span>
              style: font:500 12px/1 var(--font-mono);color:var(--fg-2)
              "{{ sheet.count }}"
          <div>
            style: height:6px;border-radius:3px;background:color-mix(in srgb,var(--fg-1) 8%,transparent);overflow:hidden
            <div>
              style: height:100%;width:{{ sheet.pct }};background:var(--primary-blue);border-radius:3px
          <div>
            style: font:400 12px/1.4 var(--font-system);color:var(--fg-2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis
            "{{ sheet.now }}"
          <button onClick="{{ stopApply }}">
            style: height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;display:flex;align-items:center;justify-content:center;gap:6px
            "{{ xs.stop }}Stop"
        <sc-if value="{{ sheet.isResult }}">
          <div>
            style: display:flex;align-items:center;gap:10px
            <span>
              style: display:flex;color:{{ sheet.tone }}
              "{{ sheet.icon }}"
            <span>
              style: font:600 15px/1.3 var(--font-system)
              "{{ sheet.title }}"
            <span>
              style: flex:1
            <span>
              style: font:500 12px/1 var(--font-mono);color:var(--fg-2)
              "{{ sheet.time }}"
          <sc-if value="{{ sheet.hasFacts }}">
            <div>
              style: display:grid;grid-template-columns:96px minmax(0,1fr);gap:6px 10px;font:400 12.5px/1.4 var(--font-system)
              <sc-for list="{{ sheet.facts }}" as="f">
                <span>
                  style: color:var(--fg-2)
                  "{{ f.k }}"
                <span>
                  style: color:{{ f.c }}
                  "{{ f.v }}"
          <div>
            style: font:400 12.5px/1.45 var(--font-system);color:var(--fg-2);text-wrap:pretty
            "{{ sheet.text }}"
          <div>
            style: display:flex;gap:8px
            <sc-for list="{{ sheet.btns }}" as="b">
              <button onClick="{{ b.run }}">
                style: flex:1;height:30px;border-radius:8px;border:0.5px solid var(--glass-stroke);background:color-mix(in srgb,var(--fg-1) 7%,transparent);color:var(--fg-1);font:600 12.5px/1 var(--font-system);cursor:pointer;white-space:nowrap;display:flex;align-items:center;justify-content:center;gap:6px
                "{{ b.icon }}{{ b.label }}"
```
