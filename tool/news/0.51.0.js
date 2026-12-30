// Pictures for 0.51.0. No words in them, the app speaks more than 30 languages.

// The window goes dark, only dots are left of it, and everything comes back.
scenes.crash = {
  seconds: 6, still: 5,
  draw(t) {
    const off = part(t, 2.0, 2.35), again = ease(part(t, 3.7, 4.2)), end = ease(part(t, 5.6, 6));
    const shake = t > 1.75 && t < 2.05 ? Math.sin(t * 90) * 5 : 0;
    const parts = [
      [104, 214, `<circle r="31" `, C.mint, 0.3],
      [198, 226, `<rect x="-38" y="-27" width="76" height="54" rx="9" `, C.red, 0.75],
      [112, 304, `<path d="M0 -30L32 25H-32Z" stroke-linejoin="round" `, C.yellow, 1.15],
      [205, 304, `<rect x="-34" y="-34" width="68" height="68" rx="34" `, C.violet, 1.5],
    ];
    const window = (inner, filled) =>
      box(38, 128, 248, 236, 16, filled ? `fill="${C.slate}"` : dots(7, C.paper)) +
      (filled ? [0, 1, 2].map((i) => `<circle cx="${58 + i * 15}" cy="147" r="4" fill="${C.paper}" fill-opacity="0.3"/>`).join('') +
        box(52, 164, 220, 186, 9, `fill="${C.night}"`) : '') + inner;
    const live = (scale) => window(parts.map(([x, y, shape, color, when]) =>
      at(x, y, `${shape}fill="${color}"/>`, { scale: scale ?? back(part(t, when, when + 0.35)) })).join(''), true);
    const ghosts = window(parts.map(([x, y, shape]) => at(x, y, `${shape}${dots(5, C.paper)}/>`)).join(''), false);
    let picture = '';
    if (t < 2.35) {
      // Like an old screen: flat first, then narrow.
      const sy = 1 - out(part(off, 0, 0.6)) * 0.985, sx = 1 - out(part(off, 0.55, 1));
      picture = `<g transform="translate(${162 + shake} 246) scale(${sx} ${sy}) translate(-162 -246)">${live()}</g>` +
        (off > 0.3 ? box(162 - 124 * sx, 244, 248 * sx, 4, 2, `fill="${C.paper}"`) : '');
    } else {
      const look = part(t, 2.5, 3.0);
      picture = `<g opacity="${look * (1 - again)}">${ghosts}</g>` +
        `<g opacity="${again * (1 - end)}" transform="translate(162 246) scale(${mix(0.94, 1, back(again))}) translate(-162 -246)">${live(1)}</g>`;
    }
    const flash = t > 1.75 && t < 2.35 ? 1 - Math.abs(part(t, 1.75, 2.35) - 0.4) * 1.6 : 0;
    const bolt = `<path d="M10 -58L-30 10H-4L-12 58L32 -14H4Z" fill="${C.red}" stroke="${C.red}" stroke-width="10" stroke-linejoin="round"/>`;
    // The dot for unsaved work.
    const mark = back(part(t, 4.35, 4.75)) * (1 - end);
    const ring = part(t, 4.5, 5.5);
    return box(0, 0, W, H, 0, `fill="${C.ink}"`) + picture +
      at(162, 246, bolt, { scale: 1.25 * clamp(flash * 1.4), opacity: clamp(flash * 2) }) +
      at(286, 128, `<circle r="${13 + ring * 22}" fill="none" stroke="${C.orange}" stroke-width="3" opacity="${(1 - ring) * mark}"/><circle r="13" fill="${C.orange}" stroke="${C.ink}" stroke-width="5"/>`, { scale: mark });
  },
};

// Letters move to another file and look the same there.
scenes.text = {
  seconds: 6, still: 4.8,
  draw(t) {
    const pick = ease(part(t, 0.6, 1.5)), fly = ease(part(t, 2.0, 3.3)), end = ease(part(t, 5.4, 6));
    const word = `
      <text x="-74" y="19" font-family="Bitter" font-weight="700" font-size="62" fill="${C.red}">A</text>
      <text x="-20" y="19" font-family="Crimson Text" font-style="italic" font-weight="600" font-size="66" fill="${C.blue}">b</text>
      <text x="22" y="19" font-family="Archivo Black" font-size="54" fill="${C.green}">c</text>`;
    const line = (y, w, color) => box(-w / 2, y, w, 9, 4.5, `fill="${color}"`);
    const card = (x, y, fill, lines, inner) => at(x, y,
      box(-112, -74, 224, 148, 16, `fill="${fill}"`) + line(48, 150, lines) + inner);
    const caret = Math.floor(t * 2) % 2 ? 0 : 1;
    const arrived = part(t, 3.2, 3.35);
    const mark = (on) => `<rect x="-84" y="-34" width="${168 * on}" height="70" rx="6" fill="${C.mint}" fill-opacity="0.55"/>`;
    const y = mix(138, 350, fly), x = 162 + Math.sin(fly * Math.PI) * 58;
    const path = 'M162 138C240 200 240 290 162 350';
    return box(0, 0, W, H, 0, `fill="${C.yellow}"`) +
      card(162, 148, C.paper, C.sand, `<g transform="translate(0 -14)">${mark(pick * (1 - part(t, 3.4, 3.8)))}${word}</g>`) +
      card(162, 352, C.ink, '#44444F', `<g transform="translate(0 -14)">
        ${arrived < 1 || end > 0 ? `<rect x="-84" y="-28" width="3.5" height="56" rx="1.7" fill="${C.mint}" opacity="${caret * (end > 0 ? end : 1)}"/>` : ''}
        <g opacity="${arrived * (1 - end)}">${word.replaceAll(C.blue, '#8AA2FF').replaceAll(C.green, '#7FD1A0')}</g></g>`) +
      `<path d="${path}" ${dots(6, C.ink, 2.6, -t * 20)} opacity="${part(t, 1.7, 2.1) * (1 - part(t, 3.2, 3.6))}"/>` +
      (t > 2 && arrived < 1 ? at(x, y - 14, `<g transform="rotate(${Math.sin(fly * Math.PI) * 9})">${box(-92, -40, 184, 82, 12, `fill="${C.paper}" stroke="${C.ink}" stroke-opacity="0.15" stroke-width="2"`)}${word}</g>`, { scale: 1 - Math.sin(fly * Math.PI) * 0.14, opacity: part(t, 2.0, 2.15) * (1 - arrived) }) : '');
  },
};

// Three sources, and the letters come from the one that is chosen.
scenes.fonts = {
  seconds: 6, still: 1.6,
  draw(t) {
    const step = 2, now = Math.floor(t / step) % 3, inside = t % step;
    const looks = [
      ['Bitter', 700, 118, C.red], ['Archivo Black', 400, 108, C.blue], ['Comic Relief', 700, 122, C.green],
    ];
    const icons = [
      // Server, cloud, computer.
      (c) => [-17, 1].map((y) => box(-21, y, 42, 15, 4, `fill="${c}"`)).join('') + [-9.5, 8.5].map((y) => `<circle cx="12" cy="${y}" r="2.6" fill="${C.paper}"/>`).join(''),
      (c) => `<path d="M-14 14A10.5 10.5 0 0 1 -14 -7A14.5 14.5 0 0 1 13 -9A11.5 11.5 0 0 1 14 14Z" fill="${c}"/>`,
      (c) => box(-18, -16, 36, 25, 4, `fill="${c}"`) + box(-24, 11, 48, 6, 3, `fill="${c}"`),
    ];
    const places = [66, 162, 258];
    const pop = back(part(inside, 0.55, 0.95)), leave = part(inside, 0.3, 0.55);
    const glyph = ([family, weight, size, color], opacity, scale) => at(162, 178,
      `<text text-anchor="middle" y="38" font-family="${family}" font-weight="${weight}" font-size="${size}" fill="${color}">Aa</text>`, { opacity, scale });
    const before = looks[(now + 2) % 3];
    return box(0, 0, W, H, 0, `fill="${C.blue}"`) + box(0, 0, W, H, 0, `fill="${C.ink}" fill-opacity="0.12"`) +
      places.map((x, i) => {
        const on = i === now ? out(part(inside, 0, 0.3)) : i === (now + 2) % 3 ? 1 - out(part(inside, 0, 0.3)) : 0;
        return `<path d="M${x} 368C${x} 320 162 330 162 268" ${dots(6, C.paper, 2.6, inside * 34)} opacity="${on * 0.95}"/>` +
          at(x, 400, `<circle r="37" fill="${C.paper}"/>` + `<circle r="45" ${dots(5, C.paper, 2.2)} opacity="${on}"/>` + icons[i](on > 0.5 ? C.red : C.ink), { scale: mix(0.86, 1.04, on) });
      }).join('') +
      box(54, 82, 216, 180, 20, `fill="${C.paper}"`) +
      (inside < 0.55 ? glyph(before, 1 - leave, 1 - 0.15 * leave) : glyph(looks[now], part(inside, 0.55, 0.7), mix(0.7, 1, pop)));
  },
};
