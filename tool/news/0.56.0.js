// Pictures for 0.56.0. No words in them, the app speaks more than 30 languages.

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

// A tablet has loaded a new version and someone taps it. Below, it arrives
// together with the other packages of a system.
scenes.system = {
  seconds: 6.2, still: 4.9,
  draw(t) {
    const end = ease(part(t, 5.7, 6.1)), stay = 1 - end;
    const load = ease(part(t, 0.4, 1.7)), tap = part(t, 1.95, 2.45), done = back(part(t, 2.15, 2.6)) * stay;
    const check = (size) => `<circle r="${size}" fill="${C.mint}"/><path d="M${-0.42 * size} ${0.04 * size}L${-0.12 * size} ${0.34 * size}L${0.46 * size} ${-0.32 * size}" fill="none" stroke="${C.ink}" stroke-width="${0.27 * size}" stroke-linecap="round" stroke-linejoin="round"/>`;
    // The dots around the logo, one after the other.
    const spots = 24;
    const ring = [...Array(spots)].map((_, i) => {
      const on = out(part(load * spots, i, i + 2)) * (1 - ease(part(t, 2.1, 2.4)));
      const a = (i / spots) * 2 * Math.PI - Math.PI / 2;
      return on > 0 ? `<circle cx="${(Math.cos(a) * 62).toFixed(1)}" cy="${(Math.sin(a) * 62).toFixed(1)}" r="${(4.3 * on).toFixed(2)}" fill="${C.red}"/>` : '';
    }).join('');
    const press = Math.sin(Math.PI * part(t, 2.0, 2.35));
    const tablet = box(-122, -92, 244, 184, 22, `fill="${C.ink}"`) + box(-108, -78, 216, 156, 10, `fill="${C.paper}"`) +
      `<circle cx="-115" cy="0" r="2.6" fill="${C.slate}"/>` + ring +
      at(0, 0, logo(74), { scale: 1 + 0.16 * done - 0.14 * press }) + at(36, 34, check(19), { scale: done });
    const come = ease(part(t, 1.3, 1.95)), leave = ease(part(t, 2.5, 3.1));
    const ripple = tap > 0 && tap < 1 ? `<circle cx="172" cy="166" r="${mix(12, 52, out(tap))}" fill="none" stroke="${C.ink}" stroke-width="${5 * (1 - tap)}"/>` : '';
    const finger = at(mix(300, 172, come) + 130 * leave, mix(360, 166, come) + 150 * leave,
      `<circle r="21" fill="${C.ink}" fill-opacity="0.82"/><circle r="21" fill="none" stroke="${C.paper}" stroke-width="4"/>`,
      { scale: 1 - 0.2 * press, opacity: come * (1 - leave) });
    // The packages fall out from behind it onto the shelf, ours is one of them.
    const colors = [C.blue, C.red, C.violet, C.green];
    const packages = colors.map((color, i) => {
      const start = 2.9 + i * 0.32, fall = part(t, start, start + 0.42);
      if (fall <= 0) return '';
      const squash = Math.sin(Math.PI * part(t, start + 0.42, start + 0.68));
      const x = 54 + i * 72, y = mix(-60, 396, fall ** 2) + 330 * end ** 2;
      const inside = i === 1 ? box(-29, -29, 58, 58, 11, `fill="${C.paper}"`) + at(0, 1, logo(50))
        : box(-29, -29, 58, 58, 11, `fill="${color}"`) + box(-7, -29, 14, 58, 0, `fill="${C.ink}" fill-opacity="0.18"`) + box(-7, -29, 14, 17, 3, `fill="${C.paper}" fill-opacity="0.75"`);
      const mark = back(part(t, 4.3 + i * 0.13, 4.65 + i * 0.13));
      return `<g transform="translate(${x} ${y + 29}) scale(${1 + 0.1 * squash} ${1 - 0.14 * squash}) translate(0 -29)">${inside}${at(23, -23, check(12), { scale: mark })}</g>`;
    }).join('');
    const shelf = box(16, 425, 292, 12, 6, `fill="${C.ink}"`);
    return box(0, 0, W, H, 0, `fill="${C.yellow}"`) + packages + shelf + at(162, 158, tablet) + ripple + finger;
  },
};
