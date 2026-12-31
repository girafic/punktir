// Pictures for 0.55.0. No words in them, the app speaks more than 30 languages.

// Dragging a selection around a few shapes.
scenes.start = {
  seconds: 5, still: 3.4,
  draw(t) {
    const grow = ease(part(t, 0.5, 2.3)), gone = ease(part(t, 4.2, 4.8));
    const from = [54, 96], to = [mix(66, 262, grow), mix(108, 372, grow)];
    const shapes = [
      [114, 158, `<circle r="37" fill="${C.blue}"/>`, `<circle r="44" `, 0.95],
      [208, 188, box(-33, -33, 66, 66, 10, `fill="${C.yellow}"`), `<rect x="-41" y="-41" width="82" height="82" rx="14" `, 1.5],
      [114, 272, `<path d="M0 -33L33 25H-33Z" fill="${C.green}" stroke="${C.green}" stroke-width="10" stroke-linejoin="round"/>`, `<path d="M0 -48L47 34H-47Z" stroke-linejoin="round" `, 1.75],
      [202, 304, `<path d="M-40 0A40 40 0 0 1 40 0Z" transform="translate(0 18)" fill="${C.violet}"/>`, `<rect x="-47" y="-29" width="94" height="54" rx="10" `, 2.05],
    ].map(([x, y, shape, frame, when]) => {
      const on = back(part(t, when, when + 0.35)) * (1 - gone);
      return at(x, y, shape + `<g opacity="${on}">${frame}${dots(4, C.ink, 2)}/></g>`, { scale: 1 + 0.06 * on });
    }).join('');
    const show = part(t, 0.3, 0.5) * (1 - gone);
    const w = to[0] - from[0], h = to[1] - from[1];
    const px = mix(to[0], 54 + 12, gone), py = mix(to[1], 96 + 12, gone);
    return box(0, 0, W, H, 0, `fill="${C.paper}"`) +
      [...Array(9)].map((_, y) => [...Array(6)].map((_, x) => `<circle cx="${27 + x * 54}" cy="${32 + y * 54}" r="1.6" fill="${C.sand}"/>`).join('')).join('') +
      box(from[0], from[1], w, h, 14, `fill="${C.red}" fill-opacity="${0.07 * show}"`) + shapes +
      `<g opacity="${show}">${box(from[0], from[1], w, h, 14, dots(9, C.ink))}</g>` +
      at(px + 7, py + 7, pointer(46)) +
      at(162, 436, logo(52));
  },
};

// A new version arrives while someone works, takes the place of the old one, and
// the drawing is there again.
scenes.install = {
  seconds: 6.5, still: 2.2,
  draw(t) {
    const load = ease(part(t, 0.6, 2.7)), done = back(part(t, 2.8, 3.2));
    const old = 1 - ease(part(t, 3.3, 3.7)), next = back(part(t, 3.75, 4.25)), end = ease(part(t, 6.0, 6.4));
    const drawing = (moved) =>
      `<circle cx="${mix(-58, -44, moved)}" cy="${mix(14, -2, moved)}" r="27" fill="${C.red}"/>` +
      box(-14, -26, 56, 56, 8, `fill="${C.yellow}"`) +
      `<path d="M74 -24L101 30H47Z" transform="translate(-4 2)" fill="${C.violet}" stroke="${C.violet}" stroke-width="8" stroke-linejoin="round"/>`;
    const moved = ease(part(t, 1.0, 1.8)) * (1 - end);
    const window = (frame, inside) => box(-122, -88, 244, 176, 16, `fill="${frame}"`) +
      box(-110, -60, 220, 136, 9, `fill="${C.paper}"`) +
      [C.red, C.yellow, C.green].map((color, i) => `<circle cx="${-104 + i * 15}" cy="-74" r="4.6" fill="${color}"/>`).join('') + inside;
    // The outline of the next one grows behind it, dot by dot.
    const length = 2 * (244 + 176) - 26, spots = 58;
    const outline = t < 3.75 ? [...Array(spots)].map((_, i) => {
      const on = out(part(load * spots, i, i + 3));
      let s = (i / spots) * length, x, y;
      const w = 244, h = 176;
      if (s < w) [x, y] = [s, 0]; else if ((s -= w) < h) [x, y] = [w, s]; else if ((s -= h) < w) [x, y] = [w - s, h]; else [x, y] = [0, h - (s - w)];
      return on > 0 ? `<circle cx="${(x - 122).toFixed(1)}" cy="${(y - 88).toFixed(1)}" r="${(3.4 * on).toFixed(2)}" fill="${C.mint}"/>` : '';
    }).join('') : '';
    const shift = 22 * (1 - ease(part(t, 3.3, 3.8)));
    const flash = part(t, 3.8, 4.5);
    const rays = flash > 0 && flash < 1 ? [...Array(12)].map((_, i) => {
      const a = (i * Math.PI) / 6;
      return `<circle cx="${Math.cos(a) * mix(120, 176, out(flash))}" cy="${Math.sin(a) * mix(90, 146, out(flash))}" r="${5 * (1 - flash)}" fill="${C.paper}"/>`;
    }).join('') : '';
    const hop = t > 0.6 && t < 2.7 ? Math.abs(Math.sin((t - 0.6) * 4.5)) * 9 : 0;
    // Below, how much of it is there.
    const track = 1 - part(t, 2.7, 2.9);
    const bar = track > 0 ? `<g opacity="${track}">${box(62, 402, 200, 14, 7, `fill="${C.ink}" fill-opacity="0.35"`)}${load > 0 ? box(62, 402, Math.max(14, 200 * load), 14, 7, `fill="${C.mint}"`) : ''}</g>` +
      at(162, 372 - hop, `<path d="M0 -16V12M-12 1L0 13L12 1" fill="none" stroke="${C.paper}" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>`, { opacity: track }) : '';
    const check = at(162, 398, `<circle r="25" fill="${C.mint}"/><path d="M-10 1L-3 8L11 -8" fill="none" stroke="${C.ink}" stroke-width="6.5" stroke-linecap="round" stroke-linejoin="round"/>`,
      { scale: done * (1 - end) });
    return box(0, 0, W, H, 0, `fill="${C.blue}"`) +
      at(162 + shift, 206 - shift, outline) +
      at(162, 206, rays) +
      (t < 3.75 ? at(162, 206, window(C.ink, drawing(moved)), { scale: old }) : at(162, 206, window(end > 0 ? C.ink : C.green, drawing(moved)), { scale: mix(0.7, 1, next), opacity: part(t, 3.75, 3.85) })) +
      (end > 0 ? at(162, 206, window(C.green, drawing(moved)), { opacity: 1 - end }) : '') +
      bar + check;
  },
};

// A finger taps a file in the list of another app, and it opens.
scenes.tapped = {
  seconds: 5.8, still: 3.4,
  draw(t) {
    const come = ease(part(t, 0.4, 1.2)), leave = ease(part(t, 1.8, 2.4));
    const grow = ease(part(t, 1.55, 2.15)) * (1 - ease(part(t, 5.0, 5.5)));
    const press = part(t, 1.25, 1.75);
    const screen = { x: 56, y: 92, w: 212, h: 300 };
    const row = (i, icon, width) => {
      const y = screen.y + 26 + i * 62, hit = i === 1 && t > 1.3 && t < 5.4;
      return box(screen.x + 14, y, screen.w - 28, 50, 11, `fill="${hit ? C.mint : C.sand}"`) + icon(screen.x + 40, y + 25) +
        box(screen.x + 68, y + 14, width, 8, 4, `fill="${C.ink}" fill-opacity="0.75"`) + box(screen.x + 68, y + 29, width * 0.55, 7, 3.5, `fill="${C.ink}" fill-opacity="0.3"`);
    };
    const picture = (x, y) => box(x - 14, y - 12, 28, 24, 6, `fill="${C.blue}"`) + `<path d="M${x - 9} ${y + 7}L${x - 2} ${y - 3}L${x + 3} ${y + 3}L${x + 6} ${y}L${x + 10} ${y + 7}Z" fill="${C.paper}"/>`;
    const text = (x, y) => box(x - 11, y - 14, 22, 28, 5, `fill="${C.violet}"`) + [-6, 0, 6].map((d) => box(x - 6, y + d - 1.5, 12, 3, 1.5, `fill="${C.paper}"`)).join('');
    const own = (x, y) => at(x, y, logo(32));
    const rows = row(0, picture, 92) + row(1, own, 76) + row(2, text, 100) + row(3, picture, 66);
    // The file grows out of its row until it fills the screen.
    const from = { x: screen.x + 14, y: screen.y + 88, w: screen.w - 28, h: 50 };
    const [x, y, w, h] = ['x', 'y', 'w', 'h'].map((k) => mix(from[k], screen[k], grow));
    const pop = (start) => back(part(t, start, start + 0.45));
    const drawing = at(118, 176, `<circle r="38" fill="${C.red}"/>`, { scale: pop(2.2) }) +
      at(202, 188, box(-34, -34, 68, 68, 10, `fill="${C.yellow}"`), { scale: pop(2.4) }) +
      at(160, 300, `<path d="M0 -44L56 40H-56Z" fill="${C.violet}" stroke="${C.violet}" stroke-width="12" stroke-linejoin="round"/>`, { scale: pop(2.6) }) +
      at(162, 242, `<rect x="-88" y="-122" width="176" height="244" rx="16" ${dots(6, C.ink, 2.4, -t * 12)}/>`, { opacity: part(t, 2.9, 3.2) });
    const file = grow > 0 ? `<clipPath id="open">${box(x, y, w, h, 12)}</clipPath><g clip-path="url(#open)">${box(x, y, w, h, 12, `fill="${C.mint}"`)}
      ${box(x, y, w, h, 12, `fill="${C.paper}" fill-opacity="${grow}"`)}<g opacity="${ease(part(grow, 0.6, 1))}">${drawing}</g></g>` : '';
    const ring = press > 0 && press < 1 ? `<circle cx="196" cy="206" r="${mix(12, 44, out(press))}" fill="none" stroke="${C.ink}" stroke-width="${5 * (1 - press)}"/>` : '';
    const finger = at(mix(300, 196, come) + 110 * leave, mix(470, 206, come) + 250 * leave,
      `<circle r="21" fill="${C.ink}" fill-opacity="0.82"/><circle r="21" fill="none" stroke="${C.paper}" stroke-width="4"/>`,
      { scale: 1 - 0.22 * Math.sin(Math.PI * clamp((t - 1.15) / 0.35)), opacity: come * (1 - leave) });
    return box(0, 0, W, H, 0, `fill="${C.orange}"`) +
      box(40, 62, 244, 360, 26, `fill="${C.ink}"`) + box(screen.x, screen.y, screen.w, screen.h, 12, `fill="${C.paper}"`) +
      `<circle cx="162" cy="77" r="4" fill="${C.slate}"/>` + rows + file + ring + finger;
  },
};
