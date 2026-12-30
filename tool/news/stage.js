// What the pictures of all versions share: size, colors, timing and small parts.
// A scene is `{seconds, still, draw(t)}`. `draw` returns SVG for the second `t`,
// `still` is the second for people who have turned animations off.
const W = 324, H = 496;
const C = {
  paper: '#FBF6EC', sand: '#E9DEC8', ink: '#22222A', night: '#17171D', slate: '#33333F',
  red: '#EB4A35', green: '#4F9A63', yellow: '#F2C35B', blue: '#4B6BD6', violet: '#8C5BD6', mint: '#7EFFF5', orange: '#FF9F43',
};
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
/// 0 before `from`, 1 after `to`.
const part = (t, from, to) => clamp((t - from) / (to - from));
const ease = (x) => (x < 0.5 ? 4 * x ** 3 : 1 - (-2 * x + 2) ** 3 / 2);
const out = (x) => 1 - (1 - x) ** 3;
const back = (x) => (x <= 0 ? 0 : x >= 1 ? 1 : 1 + 2.7 * (x - 1) ** 3 + 1.7 * (x - 1) ** 2);
const mix = (a, b, x) => a + (b - a) * x;
const at = (x, y, inner, { scale = 1, turn = 0, opacity = 1 } = {}) =>
  opacity <= 0 || scale <= 0 ? '' :
  `<g transform="translate(${x} ${y}) rotate(${turn}) scale(${scale})" opacity="${opacity}">${inner}</g>`;
const box = (x, y, w, h, r, more = '') => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" ${more}/>`;
/// The dotted outline of the logo.
const dots = (width, color, gap = 2.4, shift = 0) =>
  `fill="none" stroke="${color}" stroke-width="${width}" stroke-linecap="round" stroke-dasharray="0.01 ${width * gap}" stroke-dashoffset="${shift}"`;
/// The pointer of the logo with its tip at 0, 0.
const pointer = (size, color = C.red) =>
  `<path d="M0 0L310 118L178 178L118 310Z" transform="scale(${size / 310})" fill="${color}" stroke="${color}" stroke-width="64" stroke-linejoin="round"/>`;
const logo = (size) => `<g transform="translate(${-size / 2} ${-size / 2}) scale(${size / 1024})">
  <rect width="1024" height="1024" rx="230" fill="${C.paper}"/>
  <g transform="translate(-22 -22)">
    <path d="M250 316V290A40 40 0 0 1 290 250H316M430 250H474M588 250H614A40 40 0 0 1 654 290V316M250 430V474M250 588V614A40 40 0 0 0 290 654H316M654 430V440M430 654H440" fill="none" stroke="${C.ink}" stroke-width="80" stroke-linecap="round" stroke-linejoin="round"/>
    <path d="M516 516L826 634L694 694L634 826Z" fill="${C.red}" stroke="${C.red}" stroke-width="64" stroke-linejoin="round"/>
  </g></g>`;
const scenes = {};
window.sceneNames = () => Object.entries(scenes).map(([name, s]) => [name, s.seconds, s.still]);
window.show = (name, t) => {
  document.getElementById('stage').innerHTML =
    `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">${scenes[name].draw(t)}</svg>`;
};
