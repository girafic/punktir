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

// The piece of a puzzle drops onto a tablet and becomes the window of a plugin.
// Someone taps its button, and every time a shape appears on the canvas.
scenes.plugins = {
  seconds: 6.4, still: 4.6,
  draw(t) {
    const end = ease(part(t, 5.8, 6.2)), stay = 1 - end;
    const drop = part(t, 0.3, 0.95), open = back(part(t, 1.0, 1.5)) * stay;
    const puzzle = (size, color, width) => `<g transform="translate(${-size / 2} ${-size / 2}) scale(${size / 16})"><path fill="${color}" stroke="${C.ink}" stroke-width="${width}" stroke-linejoin="round" d="M13.152 5.819c.61.609 1.516 1.232 1.516 2.181 0 .96-.93 1.595-1.545 2.21-.438.438-1.023.05-1.203-.433a1.69 1.69 0 0 0-1.207-1.05 1.69 1.69 0 0 0-1.535.45 1.69 1.69 0 0 0-.45 1.536 1.69 1.69 0 0 0 1.05 1.207c.483.18.855.78.432 1.203l-1.073 1.074c-.298.299-.715.471-1.137.471s-.838-.172-1.136-.47l-1.045-1.046a.7.7 0 0 0-.585-.193c-.329.049-.56.336-.68.645a1.69 1.69 0 0 1-1.21 1.026 1.69 1.69 0 0 1-1.521-.453 1.69 1.69 0 0 1-.453-1.52 1.69 1.69 0 0 1 1.026-1.211c.503-.195.896-.82.452-1.265L1.803 9.136A1.62 1.62 0 0 1 1.332 8c0-.939.885-1.55 1.488-2.153.484-.484 1.115-.05 1.327.471A1.69 1.69 0 0 0 5.36 7.322a1.69 1.69 0 0 0 1.508-.455 1.69 1.69 0 0 0 .456-1.508 1.69 1.69 0 0 0-1.005-1.214c-.52-.211-.955-.843-.471-1.326C6.461 2.206 7.038 1.33 8 1.332c.95 0 1.572.907 2.181 1.516.461.46 1.07.051 1.265-.452a1.69 1.69 0 0 1 1.21-1.026 1.69 1.69 0 0 1 1.521.453c.392.391.567.978.453 1.52a1.69 1.69 0 0 1-1.026 1.211c-.503.195-.913.804-.452 1.265"/></g>`;
    const tablet = box(-136, -196, 272, 392, 26, `fill="${C.ink}"`) + box(-122, -180, 244, 360, 12, `fill="${C.paper}"`) +
      `<circle cx="0" cy="-188" r="2.6" fill="${C.slate}"/>`;
    // One shape for every tap.
    const taps = [2.0, 2.75, 3.5];
    const pop = (i) => back(part(t, taps[i] + 0.12, taps[i] + 0.52)) * stay;
    const shapes = at(-62, -112, `<circle r="40" fill="${C.red}"/>`, { scale: pop(0) }) +
      at(50, -98, box(-40, -40, 80, 80, 12, `fill="${C.blue}"`), { scale: pop(1), turn: 10 }) +
      at(-50, -8, `<path d="M0 -44L44 34L-44 34Z" fill="${C.green}" stroke="${C.green}" stroke-width="8" stroke-linejoin="round"/>`, { scale: pop(2) });
    const press = Math.max(...taps.map((at) => Math.sin(Math.PI * part(t, at - 0.1, at + 0.22))));
    // The window grows out of the piece, which moves into its header.
    const header = ease(part(t, 1.0, 1.45)) * stay;
    const window = at(30, 100, box(-82, -62, 164, 124, 16, `fill="${C.ink}"`) + box(-82, -62, 164, 34, 16, `fill="${C.slate}"`) + box(-82, -44, 164, 16, 0, `fill="${C.slate}"`) +
      at(0, 17, box(-60, -22, 120, 44, 14, `fill="${C.mint}"`) + box(-26, -4, 52, 8, 4, `fill="${C.ink}"`), { scale: 1 - 0.09 * press }), { scale: open });
    const piece = drop <= 0 ? '' : at(mix(30, -34, header), mix(mix(-330, 100, out(drop)), 55, header) + 420 * end ** 2,
      puzzle(mix(118, 24, header), C.yellow, mix(0.7, 1, header)), { turn: mix(mix(-50, 0, out(drop)), 0, header) });
    const come = ease(part(t, 1.45, 1.95)), leave = ease(part(t, 4.0, 4.55));
    const finger = at(mix(330, 206, come) + 120 * leave, mix(520, 376, come) + 140 * leave,
      `<circle r="21" fill="${C.ink}" fill-opacity="0.82"/><circle r="21" fill="none" stroke="${C.paper}" stroke-width="4"/>`,
      { scale: 1 - 0.2 * press, opacity: come * (1 - leave) });
    const ripple = taps.map((start) => {
      const on = part(t, start, start + 0.5);
      return on > 0 && on < 1 ? `<circle cx="206" cy="376" r="${mix(14, 56, out(on))}" fill="none" stroke="${C.paper}" stroke-width="${5 * (1 - on)}"/>` : '';
    }).join('');
    return box(0, 0, W, H, 0, `fill="${C.violet}"`) + at(162, 248, tablet + shapes + window + piece) + ripple + finger;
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
