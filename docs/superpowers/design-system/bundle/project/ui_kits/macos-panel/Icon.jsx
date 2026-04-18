/* global React */
const h = React.createElement;

function Icon({ name, size = 16, color = 'currentColor', strokeWidth = 1.8 }) {
  const paths = {
    brain: [
      h('path', { key: 1, d: "M9 4c-1.5 0-2.6 1-2.8 2.4A2.6 2.6 0 0 0 4 9c0 .7.3 1.4.7 1.9A2.6 2.6 0 0 0 4 13c0 .9.5 1.7 1.2 2.1A2.6 2.6 0 0 0 7.5 18c.6 0 1.2-.2 1.7-.5.5.6 1.3 1 2.3 1" }),
      h('path', { key: 2, d: "M15 4c1.5 0 2.6 1 2.8 2.4A2.6 2.6 0 0 1 20 9c0 .7-.3 1.4-.7 1.9A2.6 2.6 0 0 1 20 13c0 .9-.5 1.7-1.2 2.1A2.6 2.6 0 0 1 16.5 18c-.6 0-1.2-.2-1.7-.5-.5.6-1.3 1-2.3 1" }),
      h('path', { key: 3, d: "M12 5v14" }),
    ],
    paperclip: [h('path', { key: 1, d: "m21 11-9.5 9.5a5 5 0 0 1-7-7L14 4a3.5 3.5 0 0 1 5 5L9.5 18.5a2 2 0 0 1-3-3L15 7" })],
    send: [
      h('path', { key: 1, d: "M12 19V5" }),
      h('path', { key: 2, d: "m5 12 7-7 7 7" }),
    ],
    more: [
      h('circle', { key: 1, cx: 12, cy: 5, r: 1.3 }),
      h('circle', { key: 2, cx: 12, cy: 12, r: 1.3 }),
      h('circle', { key: 3, cx: 12, cy: 19, r: 1.3 }),
    ],
    note: [
      h('rect', { key: 1, x: 4, y: 4, width: 16, height: 16, rx: 2 }),
      h('path', { key: 2, d: "M8 9h8M8 13h6" }),
    ],
    trash: [
      h('path', { key: 1, d: "M3 6h18" }),
      h('path', { key: 2, d: "M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2" }),
      h('path', { key: 3, d: "M6 6v14a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2V6" }),
    ],
    wrench: [h('path', { key: 1, d: "M14.7 6.3a4 4 0 1 1-5.4 5.4L3 18v3h3l6.3-6.3a4 4 0 0 1 5.4-5.4l-2.5 2.5-2-2 2.5-2.5z" })],
    check: [
      h('circle', { key: 1, cx: 12, cy: 12, r: 10 }),
      h('path', { key: 2, d: "m9 12 2 2 4-4" }),
    ],
    sparkles: [h('path', { key: 1, d: "M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M5.6 18.4l2.1-2.1M16.3 7.7l2.1-2.1" })],
    list: [
      h('line', { key: 1, x1: 8, y1: 6, x2: 21, y2: 6 }),
      h('line', { key: 2, x1: 8, y1: 12, x2: 21, y2: 12 }),
      h('line', { key: 3, x1: 8, y1: 18, x2: 21, y2: 18 }),
      h('circle', { key: 4, cx: 3.5, cy: 6, r: 1 }),
      h('circle', { key: 5, cx: 3.5, cy: 12, r: 1 }),
      h('circle', { key: 6, cx: 3.5, cy: 18, r: 1 }),
    ],
    cpu: [
      h('rect', { key: 1, x: 4, y: 4, width: 16, height: 16, rx: 2 }),
      h('rect', { key: 2, x: 9, y: 9, width: 6, height: 6 }),
      h('path', { key: 3, d: "M9 1v3M15 1v3M9 20v3M15 20v3M20 9h3M20 14h3M1 9h3M1 14h3" }),
    ],
    memory: [
      h('rect', { key: 1, x: 2, y: 3, width: 20, height: 8, rx: 1 }),
      h('path', { key: 2, d: "M6 19v-3M10 19v-3M14 19v-3M18 19v-3M8 11V9M12 11V9M16 11V9M2 19h20" }),
    ],
    zap: [h('path', { key: 1, d: "m13 2-9 12h7l-1 8 9-12h-7l1-8z" })],
    book: [
      h('path', { key: 1, d: "M4 19.5A2.5 2.5 0 0 1 6.5 17H20" }),
      h('path', { key: 2, d: "M6.5 2H20v20H6.5A2.5 2.5 0 0 1 4 19.5v-15A2.5 2.5 0 0 1 6.5 2z" }),
    ],
  };
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke={color} strokeWidth={strokeWidth} strokeLinecap="round" strokeLinejoin="round" style={{ flexShrink: 0 }}>
      {paths[name]}
    </svg>
  );
}

window.Icon = Icon;
