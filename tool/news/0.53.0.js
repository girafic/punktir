// Pictures for 0.53.0. No words in them, the app speaks more than 30 languages.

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

// Two files, each with a double click, and both end up in the same window.
scenes.files = {
  seconds: 6, still: 4.6,
  draw(t) {
    const end = ease(part(t, 5.5, 5.95));
    const places = [[98, 398], [226, 398]];
    const clicks = [1.0, 2.9];
    const drawings = [
      `<circle r="42" fill="${C.green}"/>` + at(46, 34, box(-24, -24, 48, 48, 9, `fill="${C.red}"`)),
      `<path d="M0 -46L50 40H-50Z" fill="${C.blue}" stroke="${C.blue}" stroke-width="10" stroke-linejoin="round"/>` + at(-44, -22, `<circle r="21" fill="${C.yellow}"/>`),
    ];
    const paper = `<path d="M-32 -42H12L34 -20V34A9 9 0 0 1 25 43H-32A9 9 0 0 1 -41 34V-33A9 9 0 0 1 -32 -42Z" fill="${C.paper}"/>` +
      `<path d="M12 -42V-29A9 9 0 0 0 21 -20H34Z" fill="${C.sand}"/>`;
    const small = [`<circle r="12" fill="${C.green}"/>`, `<path d="M0 -12L13 11H-13Z" fill="${C.blue}" stroke="${C.blue}" stroke-width="4" stroke-linejoin="round"/>`];
    const open = clicks.map((when) => back(part(t, when + 0.55, when + 0.95)) * (1 - end));
    const now = t > clicks[1] + 0.6 ? 1 : 0;
    const show = out(part(t, clicks[now] + 0.55, clicks[now] + 0.9)) * (1 - end);
    // The window with its tabs.
    const window = box(38, 62, 248, 236, 16, `fill="${C.slate}"`) +
      [0, 1].map((i) => at(96 + i * 98, 84, box(-44, -13, 88, 26, 8, `fill="${i === now ? C.night : C.ink}"`) +
        at(-28, 0, small[i], { scale: 0.55 }) + box(-12, -3, 40, 6, 3, `fill="${C.paper}" fill-opacity="${i === now ? 0.7 : 0.3}"`), { scale: open[i] })).join('') +
      box(50, 106, 224, 180, 9, `fill="${C.night}"`) +
      at(162, 196, drawings[now], { scale: mix(0.6, 1, back(show)), opacity: show });
    const files = places.map(([x, y], i) => {
      const press = clicks.map((when) => [when, when + 0.22]).flat().slice(i * 2, i * 2 + 2)
        .reduce((sum, when) => sum + (t > when && t < when + 0.14 ? 1 : 0), 0);
      const chosen = part(t, clicks[i], clicks[i] + 0.1) * (1 - part(t, clicks[i] + 1.2, clicks[i] + 1.4));
      const ring = part(t, clicks[i] + 0.22, clicks[i] + 0.8);
      return `<rect x="${x - 50}" y="${y - 52}" width="100" height="104" rx="16" ${dots(5, C.ink)} opacity="${chosen}"/>` +
        at(x, y, paper + at(-3, 8, small[i]), { scale: 1 - 0.07 * press }) +
        (ring > 0 && ring < 1 ? `<circle cx="${x + 8}" cy="${y + 8}" r="${14 + ring * 44}" ${dots(5, C.red, 2.4)} opacity="${1 - ring}"/>` : '');
    }).join('');
    // What was opened flies up.
    const flight = clicks.map((when, i) => {
      const way = ease(part(t, when + 0.25, when + 0.75));
      if (way <= 0 || way >= 1) return '';
      return at(mix(places[i][0], 96 + i * 98, way), mix(places[i][1], 84, way), paper + at(-3, 8, small[i]), { scale: mix(1, 0.3, way), opacity: 0.85, turn: Math.sin(way * Math.PI) * (i ? 9 : -9) });
    }).join('');
    const spots = [[262, 330], [106, 406], [234, 406], [262, 330]];
    const go = [ease(part(t, 0.3, 0.9)), ease(part(t, 2.1, 2.7)), ease(part(t, 4.1, 4.8))];
    const [px, py] = go.reduce(([x, y], way, i) => [mix(x, spots[i + 1][0], way), mix(y, spots[i + 1][1], way)], spots[0]);
    return box(0, 0, W, H, 0, `fill="#B79CEB"`) + window + files + flight + at(px, py, pointer(44));
  },
};

// A frame around very many boards, and all of them follow at once.
scenes.large = {
  seconds: 5, still: 3.2,
  draw(t) {
    const colors = [C.red, C.blue, C.green, C.violet, C.orange];
    const grow = ease(part(t, 0.4, 1.7)), end = ease(part(t, 4.3, 4.9));
    const drag = ease(part(t, 2.2, 2.95)) * (1 - end);
    const by = [38 * drag, 46 * drag];
    const columns = 6, rows = 10, step = 36;
    const from = [36, 40], to = [from[0] + columns * step + 2, from[1] + rows * step + 2];
    const tip = [mix(from[0], to[0], grow), mix(from[1], to[1], grow)];
    const shows = part(t, 0.3, 0.45) * (1 - part(t, 4.35, 4.6));
    const boards = [...Array(rows)].map((_, y) => [...Array(columns)].map((_, x) => {
      const [left, top] = [from[0] + 5 + x * step, from[1] + 5 + y * step];
      const isIn = left + 14 < tip[0] && top + 14 < tip[1] && shows > 0;
      const tall = (x * 7 + y * 5) % 3 === 0;
      return `<g transform="translate(${by[0]} ${by[1]})">` +
        box(left, top, 28, 28, 5, `fill="${C.paper}"`) +
        box(left + 5.5, top + 5.5, tall ? 8 : 17, tall ? 17 : 8, 2.5, `fill="${colors[(x * 3 + y * 2) % 5]}"`) +
        (isIn ? box(left - 2, top - 2, 32, 32, 7, `fill="none" stroke="${C.mint}" stroke-width="2.6" opacity="${shows}"`) : '') + '</g>';
    }).join('')).join('');
    const frame = box(from[0], from[1], tip[0] - from[0], tip[1] - from[1], 10, dots(5, C.mint, 2.4));
    const fades = 1 - part(t, 1.75, 1.95);
    // From the corner of the frame onto a board, and with it.
    const grip = [from[0] + 4.5 * step, from[1] + 6.5 * step];
    const over = ease(part(t, 1.75, 2.15));
    const home = [from[0] - 6, from[1] - 4];
    const at1 = [mix(tip[0], grip[0], over) + by[0], mix(tip[1], grip[1], over) + by[1]];
    const pointed = [mix(at1[0], home[0], end), mix(at1[1], home[1], end)];
    return box(0, 0, W, H, 0, `fill="#2B3A67"`) + boards +
      `<g opacity="${shows * fades}">${frame}</g>` + at(pointed[0], pointed[1], pointer(40));
  },
};
