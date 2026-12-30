// Pictures for 0.52.0. No words in them, the app speaks more than 30 languages.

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
