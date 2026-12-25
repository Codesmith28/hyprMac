// The animated desktops. A scene is a list of steps; each step says where the windows
// are, and CSS transitions do the moving.
(() => {
  // Tiles as [x, y, width, height], in parts of the screen.
  const FULL = [0, 0, 1, 1], L = [0, 0, .5, 1], R = [.5, 0, .5, 1];
  const LT = [0, 0, .5, .5], LB = [0, .5, .5, .5], RT = [.5, 0, .5, .5], RB = [.5, .5, .5, .5];
  const R1 = [.5, 0, .25, 1], R2 = [.75, 0, .25, 1];
  const CENTER = [.27, .17, .46, .62], SMALL = [.34, .2, .32, .58];
  const slot = (i, up = 0) => [i / 4, .24 - up, .25, .5]; // a Desktop card in the row

  const line = (w) => `<i style="width:${w}%"></i>`;
  const APPS = {
    term: ['Terminal', '<p><b>$</b> git status</p><p class="dim">nothing to commit</p><p><b>$</b> <span class="caret"></span></p>'],
    web: ['Browser', `<div class="url">github.com</div><div class="block"></div>${line(90)}${line(72)}${line(81)}`],
    code: ['Editor', '<p class="dim">-- init.lua</p><p>gaps = {</p><p>&nbsp; inner = <b>6</b>,</p><p>&nbsp; outer = <b>6</b>,</p><p>}</p>'],
    notes: ['Notes', `<h6></h6>${line(84)}${line(66)}${line(76)}${line(48)}`],
    calc: ['Calculator', `<div class="sum">1,337</div><div class="pad">${'<i></i>'.repeat(16)}</div>`],
  };
  const DESKS = { a: '1fr 1fr', b: '2fr 1fr', c: '1fr', d: '1fr 1fr 1fr' }; // columns on each card

  // keys and text show under the screen until the next step that has text. osd is hyprMac's own popup.
  const SCENES = {
    hero: [
      { text: 'One window fills the Desktop', focus: 'term', at: { term: FULL } },
      { text: 'Open another and they share it', focus: 'web', at: { term: L, web: R } },
      { text: 'The next one splits the longer side', focus: 'code', at: { term: L, web: RT, code: RB } },
      { keys: '⌥⇧⌘K', text: 'Swap up', focus: 'code', at: { term: L, web: RB, code: RT } },
      { keys: '⌥⇧R', text: 'Flip the split', focus: 'code', at: { term: L, code: R1, web: R2 } },
      { keys: '⌥⇧2', text: 'Throw it to Desktop 2', osd: 'Editor ➔ Desktop 2', desk: 2, lift: 'code', focus: 'code', at: { term: L, web: R2, code: [...R1, 2], notes: [...FULL, 2] }, ms: 900 },
      { desk: 2, focus: 'code', at: { term: L, web: R, code: [...R, 2], notes: [...L, 2] } },
      { keys: '⌥1', text: 'Back on Desktop 1, the gap is closed', osd: 'Desktop 1', focus: 'web', at: { term: L, web: R, code: [...R, 2], notes: [...L, 2] } },
      { text: 'Small windows float', focus: 'calc', at: { term: L, web: R, calc: SMALL, code: [...R, 2], notes: [...L, 2] } },
    ],
    focus: [
      { keys: '⌥⇧H', text: 'Focus left', focus: 'term', at: { term: L, web: RT, code: RB } },
      { keys: '⌥⇧L', text: 'Focus right', focus: 'web', at: { term: L, web: RT, code: RB } },
      { keys: '⌥⇧J', text: 'Focus down', focus: 'code', at: { term: L, web: RT, code: RB } },
    ],
    throw: [
      { text: 'The browser is on Desktop 1', focus: 'web', at: { term: L, web: R, notes: [...FULL, 2] } },
      { keys: '⌥⇧2', text: 'Throw the browser to Desktop 2', osd: 'Browser ➔ Desktop 2', desk: 2, lift: 'web', focus: 'web', at: { term: L, web: [...R, 2], notes: [...FULL, 2] }, ms: 900 },
      { desk: 2, focus: 'web', at: { term: FULL, web: [...R, 2], notes: [...L, 2] } },
      { keys: '⌥1', text: 'The terminal took the free space', osd: 'Desktop 1', focus: 'term', at: { term: FULL, web: [...R, 2], notes: [...L, 2] } },
      { keys: '⌥2', text: 'Back to the browser', osd: 'Desktop 2', desk: 2, focus: 'web', at: { term: FULL, web: [...R, 2], notes: [...L, 2] } },
      { keys: '⌥⇧1', text: 'Throw it back', osd: 'Browser ➔ Desktop 1', lift: 'web', focus: 'web', at: { term: FULL, web: R, notes: [...L, 2] }, ms: 900 },
    ],
    swap: [
      { keys: '⌥⇧⌘H', text: 'Swap left', focus: 'term', at: { term: L, web: RT, code: RB } },
      { keys: '⌥⇧⌘L', text: 'Swap right', focus: 'term', at: { web: L, term: RT, code: RB } },
      { keys: '⌥⇧⌘J', text: 'Swap down', focus: 'term', at: { web: L, code: RT, term: RB } },
      { keys: '⌥⇧⌘K', text: 'Swap up', focus: 'term', at: { web: L, term: RT, code: RB } },
    ],
    float: [
      { keys: '⌥⇧F', text: 'Tile it', osd: 'Notes: Tiled', focus: 'notes', at: { term: L, web: RT, notes: RB } },
      { keys: '⌥⇧F', text: 'Float it, and the others fill the gap', osd: 'Notes: Floated', focus: 'notes', at: { term: L, web: R, notes: CENTER } },
    ],
    split: [
      { text: 'The right half is stacked', focus: 'web', at: { term: L, web: RT, code: RB } },
      { keys: '⌥⇧R', text: 'Side by side', focus: 'web', at: { term: L, web: R1, code: R2 } },
      { keys: '⌥⇧R', text: 'Stacked', focus: 'web', at: { term: L, web: RT, code: RB } },
      { keys: '⇧', text: 'Or hold Shift and drag', focus: 'code', mouse: [.72, .53], at: { term: L, web: RT, code: RB }, ms: 1100 },
      { focus: 'code', lift: 'code', mouse: [.3, .85], at: { term: L, web: RT, code: [.08, .82, .5, .5] }, ms: 1000 },
      { keys: '⇧', text: 'Drop it on a side to split that tile', focus: 'code', mouse: [.3, .85], at: { term: LT, web: R, code: LB } },
    ],
    desktops: [
      { text: 'You are on Desktop 2', focus: 'b', at: { a: slot(0), b: slot(1), c: slot(2), d: slot(3) }, names: 'abcd' },
      { keys: '⌃⌥⇧4', text: 'Move it to position 4', focus: 'b', lift: 'b', at: { a: slot(0), c: slot(1), d: slot(2), b: slot(3, .12) }, names: 'abcd', ms: 700 },
      { focus: 'b', at: { a: slot(0), c: slot(1), d: slot(2), b: slot(3) }, names: 'abcd', ms: 700 },
      { text: 'macOS renumbers them', osd: 'Desktop 2 is now Desktop 4', focus: 'b', at: { a: slot(0), c: slot(1), d: slot(2), b: slot(3) }, names: 'acdb', ms: 2600 },
      { keys: '⌃⌥⇧2', text: 'Move it back to position 2', focus: 'b', lift: 'b', at: { a: slot(0), b: slot(1, .12), c: slot(2), d: slot(3) }, names: 'acdb', ms: 700 },
      { focus: 'b', at: { a: slot(0), b: slot(1), c: slot(2), d: slot(3) }, names: 'acdb', ms: 700 },
      { text: 'And they are renumbered again', osd: 'Desktop 4 is now Desktop 2', focus: 'b', at: { a: slot(0), b: slot(1), c: slot(2), d: slot(3) }, names: 'abcd' },
    ],
  };

  const ICONS = { '⌥': 'k-opt', '⇧': 'k-shift', '⌘': 'k-cmd', '⌃': 'k-ctrl' };
  const caps = (keys) => [...keys].map((k) => `<kbd class="kbd ${ICONS[k] || ''}">${k}</kbd>`).join('');
  const hills = '<svg viewBox="0 0 160 100" preserveAspectRatio="none"><path d="M0 62 38 36l30 24 34-34 58 44v30H0z"/><path d="M0 84 30 66l38 20 44-28 48 26v16H0z"/></svg>';
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

  function build(root) {
    const steps = SCENES[root.dataset.scene];
    const make = (cls, html = '') => {
      const e = document.createElement('div');
      e.className = cls;
      e.innerHTML = html;
      return e;
    };
    const screen = make('screen'), hint = make('hint'), osd = make('osd'), mouse = make('mouse', '<svg viewBox="0 0 12 18"><path d="M1 1v13l3.2-3 2.2 5.4 2.4-1L6.6 10H11z"/></svg>');
    const cards = 'names' in steps[0];
    const desks = cards ? [] : [1, 2].map((n) => screen.appendChild(make(`desk desk-${n}`, hills)));
    const wins = {};
    for (const id of new Set(steps.flatMap((s) => Object.keys(s.at)))) {
      wins[id] = screen.appendChild(cards
        ? make('card', `<div class="card-desk" style="grid-template-columns:${DESKS[id]}">${'<i></i>'.repeat(DESKS[id].split(' ').length)}</div><span></span>`)
        : make('win', `<div class="bar"><u></u><u></u><u></u><span>${APPS[id][0]}</span></div><div class="app app-${id}">${APPS[id][1]}</div>`));
    }
    screen.append(osd, mouse);
    root.append(screen, hint);

    const place = (step) => {
      const here = step.desk || 1;
      desks.forEach((d, i) => d.style.setProperty('--d', i + 1 - here));
      for (const [id, e] of Object.entries(wins)) {
        const [x, y, w, h, desk = 1] = step.at[id] || [];
        e.classList.toggle('open', id in step.at);
        e.classList.toggle('focus', id === step.focus);
        e.classList.toggle('lift', id === step.lift);
        if (id in step.at) for (const [k, v] of Object.entries({ x, y, w, h, d: desk - here })) e.style.setProperty(`--${k}`, v);
        if (cards) {
          const name = `Desktop ${step.names.indexOf(id) + 1}`, label = e.lastChild;
          if (label.textContent && label.textContent !== name) label.animate([{ color: 'var(--accent-blue)', transform: 'scale(1.18)' }, {}], 900);
          label.textContent = name;
        }
      }
      mouse.classList.toggle('open', 'mouse' in step);
      if (step.mouse) step.mouse.forEach((v, i) => mouse.style.setProperty(i ? '--y' : '--x', v));
      osd.classList.toggle('open', 'osd' in step);
      if (step.osd) osd.textContent = step.osd;
    };

    let i = 0, timer;
    const play = () => {
      const step = steps[i];
      if (step.text) hint.innerHTML = `<span class="caps">${caps(step.keys || '')}</span><span>${step.text}</span>`;
      const wait = step.keys ? 260 : 0; // the key goes down, then the windows move
      timer = setTimeout(() => {
        place(step);
        i = (i + 1) % steps.length;
        timer = setTimeout(play, step.ms || 2100);
      }, wait);
    };
    place(steps[0]);
    if (still) return void (hint.innerHTML = `<span>${root.getAttribute('aria-label')}</span>`);
    // Only what is on screen runs.
    new IntersectionObserver(([e]) => { clearTimeout(timer); if (e.isIntersecting) play(); }, { threshold: .3 }).observe(root);
  }
  document.querySelectorAll('.scene').forEach(build);
})();
