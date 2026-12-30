// Pictures for 0.54.0. No words in them, the app speaks more than 30 languages.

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

// The line to the server breaks, someone goes on, and later the changes follow.
scenes.offline = {
  seconds: 7, still: 3.4,
  draw(t) {
    const cut = 1.0, back_ = 4.1, end = ease(part(t, 6.4, 6.9));
    const isCut = t >= cut && t < back_;
    const moved = ease(part(t, 1.9, 2.9)) * (1 - end), sent = ease(part(t, 4.5, 5.3));
    const there = back(part(t, 5.2, 5.6)) * (1 - end);
    const star = (size, color) => `<path d="${[...Array(10)].map((_, i) => {
      const r = (i % 2 ? 0.46 : 1) * size, a = (i * Math.PI) / 5 - Math.PI / 2;
      return (i ? 'L' : 'M') + (r * Math.cos(a)).toFixed(2) + ' ' + (r * Math.sin(a)).toFixed(2);
    }).join('')}Z" fill="${color}" stroke="${color}" stroke-width="${size * 0.22}" stroke-linejoin="round"/>`;
    // The server with a small copy of the drawing.
    const server = [-37, 3].map((y) => box(-62, y, 124, 34, 9, `fill="${C.paper}"`)).join('') +
      [-20, 20].map((y) => `<circle cx="44" cy="${y}" r="5" fill="${isCut ? C.orange : C.green}"/>`).join('') +
      at(-42, -20, `<circle r="7" fill="${C.blue}"/>`) +
      at(mix(-18, 6, there), -20, star(8, C.red));
    // The line, dotted as in the logo.
    const gap = t < cut ? 0 : isCut ? out(part(t, cut, cut + 0.3)) : 1 - out(part(t, back_, back_ + 0.35));
    const runs = -t * 26 * (isCut ? 0 : 1);
    const line = [[152, 152 + 24], [262, 262 - 24]].map(([from, short]) => {
      const middle = 207;
      const to = mix(middle, short, gap);
      return `<path d="M162 ${from}V${to}" ${dots(7, C.paper, 2.3, from < middle ? runs : -runs)} opacity="${isCut ? 0.45 : 1}"/>`;
    }).join('') + at(162, 207, `<path d="M-11 -11L11 11M11 -11L-11 11" stroke="${C.red}" stroke-width="9" stroke-linecap="round"/>`,
      { scale: t < cut ? 0 : isCut ? back(part(t, cut + 0.1, cut + 0.45)) : 1 - part(t, back_, back_ + 0.2) });
    // The window with the drawing.
    const x = mix(-34, 44, moved), y = mix(26, -22, moved);
    const window = box(-122, -92, 244, 184, 16, `fill="${C.slate}"`) + box(-110, -64, 220, 144, 9, `fill="${C.paper}"`) +
      `<circle cx="-104" cy="-78" r="5.5" fill="${moved > 0.02 && sent < 1 ? C.orange : C.green}"/>` +
      box(-90, -81, 52, 6, 3, `fill="${C.paper}" fill-opacity="0.6"`) +
      at(-62, -18, `<circle r="26" fill="${C.blue}"/>`) + at(62, 44, box(-26, -18, 52, 36, 7, `fill="${C.green}"`)) +
      at(x, y, star(27, C.red)) +
      (t > 1.8 && t < 3.3 ? at(x, y, `<rect x="-36" y="-36" width="72" height="72" rx="9" ${dots(4, C.ink, 2)}/>`, { opacity: part(t, 1.8, 1.9) * (1 - part(t, 3.1, 3.3)) }) : '');
    const flight = sent > 0 && sent < 1 ? at(162, mix(262, 128, sent), star(15, C.red), { turn: sent * 72 }) : '';
    const go = ease(part(t, 1.3, 1.85)), rest = ease(part(t, 3.2, 3.9));
    const [px, py] = [mix(mix(270, 162 - 28, go), 268, rest) + 78 * moved * (1 - rest), mix(mix(452, 352 + 34, go), 456, rest) - 48 * moved * (1 - rest)];
    return box(0, 0, W, H, 0, `fill="#2F6F7E"`) + line + at(162, 104, server) + at(162, 360, window) + flight + at(px, py, pointer(42));
  },
};

// A computer hands out what is installed on it, and a text takes one after the
// other.
scenes.installed = {
  seconds: 6, still: 2.0,
  draw(t) {
    const step = 2, now = Math.floor(t / step) % 3, inside = t % step;
    const looks = [
      ['Bitter', 700, C.red], ['Archivo Black', 400, C.blue], ['Comic Relief', 700, C.green],
    ];
    const glyph = ([family, weight, color], size) =>
      `<text text-anchor="middle" y="${size * 0.33}" font-family="${family}" font-weight="${weight}" font-size="${size}" fill="${color}">Aa</text>`;
    const rows = [318, 366, 414];
    const pick = (i) => i === now ? out(part(inside, 0.25, 0.5)) : i === (now + 2) % 3 ? 1 - out(part(inside, 0.25, 0.5)) : 0;
    const pop = back(part(inside, 0.6, 1.0)), leave = part(inside, 0.4, 0.6);
    const list = rows.map((y, i) => {
      const on = pick(i);
      return box(62, y - 20, 200, 40, 10, `fill="${C.sand}" fill-opacity="${on}"`) +
        at(92, y, glyph(looks[i], 24)) + box(118, y - 4, [96, 70, 110][i], 8, 4, `fill="${C.ink}" fill-opacity="${mix(0.22, 0.75, on)}"`) +
        (on > 0 ? at(244, y, `<path d="M-7 0L-2 5L8 -6" fill="none" stroke="${C.ink}" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>`, { opacity: on }) : '');
    }).join('');
    const before = looks[(now + 2) % 3];
    const shown = inside < 0.6
      ? at(162, 152, glyph(before, 104), { opacity: 1 - leave, scale: 1 - 0.15 * leave })
      : at(162, 152, glyph(looks[now], 104), { opacity: part(inside, 0.6, 0.75), scale: mix(0.7, 1, pop) });
    // From one row to the next, and back to the top at the end.
    const from = rows[(now + 2) % 3], to = rows[now];
    const py = mix(from, to, ease(part(inside, 0, 0.35)));
    return box(0, 0, W, H, 0, `fill="${C.yellow}"`) +
      box(38, 56, 248, 192, 18, `fill="${C.ink}"`) + box(50, 68, 224, 168, 9, `fill="${C.paper}"`) + shown +
      `<path d="M138 248H186L194 274H130Z" fill="${C.ink}"/>` + box(106, 270, 112, 10, 5, `fill="${C.ink}"`) +
      box(50, 290, 224, 152, 16, `fill="${C.paper}"`) + list + at(186, py + 6, pointer(38));
  },
};
