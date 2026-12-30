// Pictures for 0.52.0. No words in them, the app speaks more than 30 languages.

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

// The badge on the icon, and the next number.
scenes.updates = {
  seconds: 5, still: 2.6,
  draw(t) {
    const pop = back(part(t, 0.7, 1.1)) * (1 - part(t, 4.5, 4.8));
    const flip = ease(part(t, 1.6, 2.2)) * (1 - ease(part(t, 4.4, 4.9)));
    const hop = t > 0.7 && t < 1.5 ? Math.abs(Math.sin((t - 0.7) * 8)) * 12 * (1.5 - t) : 0;
    const rings = [0, 1].map((i) => {
      const x = ((t / 2.5 + i / 2) % 1);
      return `<circle cx="162" cy="206" r="${70 + x * 90}" ${dots(6, C.ink, 2.8)} opacity="${(1 - x) * 0.55 * pop}"/>`;
    }).join('');
    const chip = (text, y, opacity) => `<text x="162" y="${394 + y}" text-anchor="middle" font-family="Work" font-weight="600" font-size="27" fill="${C.paper}" opacity="${opacity}">${text}</text>`;
    return box(0, 0, W, H, 0, `fill="#7FD1A0"`) + rings +
      at(162, 206 - hop, `<rect x="-62" y="-58" width="124" height="124" rx="30" fill="${C.ink}" fill-opacity="0.16"/>` + logo(124)) +
      at(218, 150 - hop, `<circle r="21" fill="${C.red}" stroke="#7FD1A0" stroke-width="6"/><path d="M0 -8V6M-7 0L0 7L7 0" fill="none" stroke="${C.paper}" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round"/>`, { scale: pop }) +
      box(102, 358, 120, 54, 27, `fill="${C.ink}"`) +
      `<clipPath id="chip">${box(102, 358, 120, 54, 27)}</clipPath><g clip-path="url(#chip)">${chip('0.52', -40 * flip, 1 - flip)}${chip('0.53', 40 * (1 - flip), flip)}</g>`;
  },
};
