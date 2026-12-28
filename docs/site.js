// The burners and the terminal on the Simmer website. Nothing here talks to a server.
(() => {
  // The colors a fire burns in, as the app draws them on a dark ground: the flame, then its core.
  const FUEL = { amber: ['#F5A524', '#FFE9B0'], blue: ['#6AA0FF', '#DCE8FF'], red: ['#F0704A', '#FFC9B5'] };
  const SVG = 'http://www.w3.org/2000/svg';
  const make = (name, attributes, parent) => {
    const node = document.createElementNS(SVG, name);
    for (const key in attributes) node.setAttribute(key, attributes[key]);
    if (parent) parent.appendChild(node);
    return node;
  };

  // A burner seen from the side: a row of small flames with their tips up, on a bar. `data-teeth`
  // is how many, `data-heat` how tall from 0 to 1, `data-fuel` the color. With no fuel it is the
  // bar alone: a burner that is not lit.
  let serial = 0;
  const light = (svg) => {
    const count = +svg.dataset.teeth || 15, heat = Math.min(1, Math.max(0.2, +svg.dataset.heat || 1));
    const fuel = FUEL[svg.dataset.fuel], step = 15.5, width = count * step, tall = 40, base = 48;
    svg.setAttribute('viewBox', `0 0 ${width} ${base + 6}`);
    svg.setAttribute('aria-hidden', 'true');
    if (fuel) {
      const id = 'burner' + (++serial);
      const gradient = make('linearGradient', { id, gradientUnits: 'userSpaceOnUse', x1: 0, y1: base, x2: 0, y2: base - tall * heat }, make('defs', {}, svg));
      make('stop', { offset: 0, 'stop-color': fuel[1] }, gradient);
      make('stop', { offset: 0.28, 'stop-color': fuel[0] }, gradient);
      make('stop', { offset: 1, 'stop-color': fuel[0], 'stop-opacity': 0.05 }, gradient);
      const glow = make('g', { class: 'glow', fill: fuel[0] }, svg), flames = make('g', { class: 'flames', fill: `url(#${id})` }, svg);
      // The same uneven row on every visit: a small generator with a fixed seed.
      let seed = count * 7919 + 17;
      const random = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
      const point = (value) => value.toFixed(1);
      for (let index = 0; index < count; index++) {
        const x = step * (index + 0.5), half = step * 0.33;
        const height = tall * heat * (0.7 + 0.3 * Math.sin(Math.PI * (index + 0.5) / count)) * (0.84 + 0.16 * random());
        const d = `M${point(x - half)} ${base}C${point(x - half)} ${point(base - height * 0.45)} ${point(x - half * 0.25)} ${point(base - height * 0.72)} ${point(x)} ${point(base - height)}`
          + `C${point(x + half * 0.25)} ${point(base - height * 0.72)} ${point(x + half)} ${point(base - height * 0.45)} ${point(x + half)} ${base}Z`;
        make('path', { d }, glow);
        make('path', { d, style: `--beat:${(0.9 + random() * 0.9).toFixed(2)}s;--lead:${(-random() * 2).toFixed(2)}s` }, flames);
      }
    }
    make('rect', { x: 0, y: base + 1, width, height: 3, rx: 1.5, fill: '#2A2A33' }, svg);
  };
  const burners = [...document.querySelectorAll('svg[data-burner]')];
  burners.forEach(light);
  // The flames only move while they can be seen.
  if ('IntersectionObserver' in window) {
    const watch = new IntersectionObserver((entries) => entries.forEach((entry) => entry.target.classList.toggle('lit', entry.isIntersecting)), { rootMargin: '80px' });
    burners.forEach((svg) => watch.observe(svg));
  } else {
    burners.forEach((svg) => svg.classList.add('lit'));
  }

  // The terminal's tabs: one pane at a time, and the arrow keys move between them. Without this
  // script every pane is shown, one under the other.
  document.querySelectorAll('[data-panes]').forEach((root) => {
    const tabs = [...root.querySelectorAll('[role=tab]')];
    const show = (tab, focus) => {
      tabs.forEach((other) => {
        const on = other === tab;
        other.setAttribute('aria-selected', on);
        other.tabIndex = on ? 0 : -1;
        document.getElementById(other.getAttribute('aria-controls')).hidden = !on;
      });
      if (focus) tab.focus();
    };
    tabs.forEach((tab) => tab.addEventListener('click', () => show(tab)));
    root.querySelector('[role=tablist]').addEventListener('keydown', (event) => {
      if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return;
      const at = tabs.findIndex((tab) => tab.getAttribute('aria-selected') === 'true');
      show(tabs[(at + (event.key === 'ArrowRight' ? 1 : tabs.length - 1)) % tabs.length], true);
      event.preventDefault();
    });
    root.classList.add('tabbed');
    show(tabs[0]);
  });
})();
