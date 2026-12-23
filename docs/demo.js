// The live model on the Bench website. Nothing here talks to a server.
// `estimate` and `plan` are ports of Forecast.estimate and ForecastAlerts.plan in
// Sources/WidgetCore/Forecast.swift, so the page behaves like the app. Keep them in step.
(() => {
  const LEAD = 600, GRACE = 180;

  const clock = (t) => new Date(t * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  const span = (seconds) => {
    const minutes = Math.round(Math.max(0, seconds) / 60);
    if (minutes < 1) return 'under a minute';
    if (minutes < 60) return minutes + ' min';
    const hours = Math.floor(minutes / 60);
    if (hours >= 48) return Math.floor(hours / 24) + 'd ' + (hours % 24) + 'h';
    return minutes % 60 === 0 ? hours + 'h' : hours + 'h ' + (minutes % 60) + 'm';
  };
  const sum = (list, pick) => list.reduce((total, item) => total + pick(item), 0);

  function estimate(samples, observed) {
    // Keep the final stretch where time and progress both move forward.
    const stretch = [];
    for (let i = samples.length - 1; i >= 0; i--) {
      const sample = samples[i], later = stretch[stretch.length - 1];
      if (later) {
        if (sample.t > later.t || sample.f > later.f) break;
        if (sample.t === later.t) continue;
      }
      stretch.push(sample);
    }
    stretch.reverse();
    if (!stretch.length) return null;
    const first = stretch[0], last = stretch[stretch.length - 1];
    const done = Math.min(1, last.f);
    if (done >= 1) return { fraction: 1, observed, finish: observed, margin: 0, cadence: null };
    const moves = [];
    for (let i = 1; i < stretch.length; i++) {
      moves.push({ time: stretch[i].t - stretch[i - 1].t, share: stretch[i].f - stretch[i - 1].f });
    }
    const gaps = moves.map((m) => m.time).sort((a, b) => a - b);
    const cadence = gaps.length ? gaps[Math.floor((gaps.length - 1) / 2)] : null;
    if (!moves.some((m) => m.share > 0)) return { fraction: done, observed, finish: null, margin: null, cadence };
    // Median seconds per unit of progress, weighted by progress. A pause cannot move it.
    const usual = (list) => {
      const sorted = list.filter((m) => m.share > 0).map((m) => [m.time / m.share, m.share]).sort((a, b) => a[0] - b[0]);
      const half = sum(sorted, (x) => x[1]) / 2;
      let total = 0;
      for (const [pace, weight] of sorted) {
        total += weight;
        if (total >= half) return pace;
      }
      return sorted[sorted.length - 1][0];
    };
    // The latest half of the stretch by time, widened until it holds three moves and some progress.
    const latest = (list) => {
      const length = sum(list, (m) => m.time);
      let from = list.length, time = 0;
      while (from > 0 && (time < length / 2 || list.length - from < 3 || !list.slice(from).some((m) => m.share > 0))) {
        from -= 1;
        time += list[from].time;
      }
      return list.slice(from);
    };
    const pace = (list) => sum(list, (m) => m.time) / sum(list, (m) => m.share);
    let window = latest(moves);
    const measured = pace(window), typical = usual(window);
    // One gap that explains most of the extra time, with no match elsewhere, is a one-off pause.
    const beyond = Math.max(0, sum(window, (m) => m.time - typical * m.share));
    const largest = Math.max(...window.map((m) => m.time - typical * m.share));
    if (largest > 0.6 * beyond && moves.filter((m) => m.time - typical * m.share >= largest / 2).length < 2) {
      window = latest(moves.map((m) => (m.time - typical * m.share >= largest ? { time: typical * m.share, share: m.share } : m)));
    }
    const expected = pace(window);
    const slowest = Math.max(measured, (last.t - first.t) / (last.f - first.f));
    const fastest = Math.min(usual(window), usual(moves));
    const left = (1 - done) * expected;
    return {
      fraction: done, observed, finish: observed + left, cadence,
      margin: Math.max((1 - done) * Math.max(slowest - expected, expected - fastest), left / 4),
    };
  }

  function plan(state, finish, started, now, alive) {
    const actions = [];
    if (state.headsUp != null && state.headsUp <= now) state.headsUpSent = true;
    if (state.overdue != null && state.overdue <= now) state.overdueSent = true;
    if (state.overdueSent && alive) {
      actions.push(['deliver', 'revised']);
      state.overdueSent = false;
      state.overdue = null;
      if (finish - now > LEAD) { state.headsUpSent = false; state.headsUp = null; }
    }
    if (!state.headsUpSent) {
      const due = finish - LEAD;
      if (started != null && finish - started < 3 * LEAD) {
        state.headsUpSent = true;
        if (state.headsUp != null) actions.push(['cancel', 'headsUp']);
      } else if (due > now) {
        if (state.headsUp == null || Math.abs(state.headsUp - due) > 30) {
          state.headsUp = due;
          actions.push(['schedule', 'headsUp', due]);
        }
      } else {
        state.headsUpSent = true;
        actions.push(finish - now > 60 ? ['deliver', 'headsUp'] : ['cancel', 'headsUp']);
        state.headsUp = now;
      }
    }
    if (!state.overdueSent) {
      const due = (alive ? Math.max(finish, now) : finish) + GRACE;
      if (due > now && (state.overdue == null || Math.abs(state.overdue - due) > 60)) {
        state.overdue = due;
        actions.push(['schedule', 'overdue', due]);
      }
    }
    return actions;
  }

  const quiet = (forecast, now) => now - forecast.observed > Math.max(600, 6 * (forecast.cadence || 0));
  const percent = (forecast) => Math.min(99, Math.round(forecast.fraction * 100)) + '%';

  function line(forecast, now, alive) {
    if (forecast.finish == null) return percent(forecast) + ' · estimating finish';
    const left = forecast.finish - now, due = '~' + clock(forecast.finish), last = clock(forecast.observed);
    if (!alive) {
      return left > 0 ? `${percent(forecast)} · about ${span(left)} left · ${due} · not confirmed since ${last}`
        : `should be finished (${due}) · not confirmed since ${last}`;
    }
    if (left <= 0) return `${percent(forecast)} · past its estimate (${due}) · still running`;
    return `${percent(forecast)} · ${span(left)} left · ${due}` + (quiet(forecast, now) ? ` · no new log since ${last}` : '');
  }

  function details(forecast, now, alive) {
    const rows = [['Progress', `${percent(forecast)} of the planned steps`]];
    if (forecast.finish != null) {
      const left = forecast.finish - now;
      rows.push(['Expected finish', clock(forecast.finish) + (forecast.margin >= 60 ? ' ± ' + span(forecast.margin) : '')]);
      rows.push(['Time left', left > 0 ? span(left) : 'past the estimate by ' + span(-left)]);
    } else rows.push(['Expected finish', 'needs a second progress reading']);
    rows.push(['Last progress', `${clock(forecast.observed)} · ${span(now - forecast.observed)} ago`]);
    rows.push(['Confirmed', alive ? 'seen running just now' : 'no · not seen running, which does not mean it ended']);
    rows.push(['Alerts', '10 min before the expected finish, and again if nothing confirms the ending']);
    return rows;
  }

  // ---- The simulated server. A run makes progress whether or not Bench can see it.
  const HOUR = 3600;
  const scenarios = {
    steady: {
      speed: 60, note: 'Three runs on one GPU box. The short one ends first and its launcher reports the result.',
      runs: [
        { name: 'Policy tuning', length: 3 * HOUR, age: 1.85 * HOUR },
        { name: 'Reward model', length: 5.2 * HOUR, age: 1.05 * HOUR },
        { name: 'Adapter sweep', length: 0.75 * HOUR, age: 0.52 * HOUR, reported: true },
      ],
    },
    evaluation: {
      speed: 120, note: 'This run stops to evaluate every tenth of the way. The pauses recur, so the estimate counts them.',
      runs: [
        { name: 'Policy tuning', length: 2.2 * HOUR, age: 1.18 * HOUR, every: 0.1, pause: 780 },
        { name: 'Reward model', length: 4 * HOUR, age: 0.4 * HOUR },
      ],
    },
    dropped: {
      speed: 120, cut: 150, note: 'SSH drops two minutes in. The reminders were already handed to macOS, so they still arrive. Reconnect when you like.',
      runs: [
        { name: 'Policy tuning', length: 2 * HOUR, age: 1.52 * HOUR },
        { name: 'Reward model', length: 2.6 * HOUR, age: 1.9 * HOUR, slows: 0.45 },
      ],
    },
  };

  const root = document.querySelector('[data-demo]');
  if (!root) return;
  const els = {
    rows: root.querySelector('[data-rows]'), time: root.querySelector('[data-time]'), link: root.querySelector('[data-link]'),
    feed: root.querySelector('[data-feed]'), note: root.querySelector('[data-note]'), play: root.querySelector('[data-play]'),
    cut: root.querySelector('[data-cut]'), host: root.querySelector('[data-host]'),
  };
  const calm = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  let world, timer;

  function start(name) {
    const scenario = scenarios[name], base = Math.floor(Date.now() / 1000 / 60) * 60;
    world = {
      name, now: base, minute: base, begun: base, speed: scenario.speed, cutAt: scenario.cut ? base + scenario.cut : null,
      connected: true, playing: !calm, open: null, feed: [],
      runs: scenario.runs.map((spec, index) => ({
        ...spec, id: index, started: base - spec.age, log: [], seen: [], alerts: {}, pending: {}, ended: null, known: false,
      })),
    };
    // History before the page opened: step the server forward from each run's start.
    for (const run of world.runs) {
      for (let t = run.started; t <= base; t += 60) advance(run, t, base);
      run.seen = run.log.slice();
    }
    els.note.textContent = scenario.note;
    root.querySelectorAll('[data-scenario]').forEach((tab) => {
      const on = tab.dataset.scenario === name;
      tab.setAttribute('aria-selected', on);
      tab.tabIndex = on ? 0 : -1;
    });
    els.feed.dataset.shown = '?';
    build();
    render();
  }

  // Progress the run has truly made by time t, logged once a minute.
  function advance(run, t, base) {
    if (run.ended != null) return;
    if (run.progress == null) { run.progress = 0; run.hold = 0; run.mark = run.every || null; }
    const slow = run.slows && t > base ? run.slows : 1;
    if (run.hold > 0) run.hold -= 60;
    else {
      run.progress += (60 / run.length) * slow;
      if (run.mark && run.progress >= run.mark) { run.hold = run.pause; run.mark += run.every; }
    }
    if (run.progress >= 1) { run.progress = 1; run.ended = t; }
    if (run.hold <= 0 || run.ended != null) run.log.push({ t, f: run.progress });
  }

  function notify(run, text, at) {
    world.feed.unshift({ at, title: 'Bench · gpu-box', text: `${run.name} · ${text}` });
    world.feed = world.feed.slice(0, 6);
  }

  function message(kind, forecast, now, alive, scheduled) {
    const finish = forecast.finish;
    if (kind === 'headsUp') return `about ${span(scheduled ? LEAD : finish - now)} left · expected ${clock(finish)}`;
    if (kind === 'overdue') return `should be finished (estimate ${clock(finish)}) · not confirmed · last update ${clock(alive ? now : forecast.observed)}`;
    return `still running · new estimate ${clock(finish)}`;
  }

  // The clock moves smoothly. The server and Bench act once per simulated minute.
  function step(seconds) {
    world.now += seconds;
    while (world.minute + 60 <= world.now) {
      world.minute += 60;
      const now = world.minute;
      if (world.cutAt && world.connected && now >= world.cutAt) { world.connected = false; world.cutAt = null; }
      for (const run of world.runs) {
        advance(run, now, world.begun);
        // macOS delivers what it was given, connected or not.
        for (const kind of Object.keys(run.pending)) {
          if (run.pending[kind].at <= now) {
            notify(run, run.pending[kind].text, run.pending[kind].at);
            delete run.pending[kind];
          }
        }
        if (run.known) continue;
        if (world.connected) {
          run.seen = run.log.slice();
          if (run.ended != null) {
            // A confirmed ending replaces anything still pending about the expected one.
            run.known = true;
            run.pending = {};
            const ran = 'ran ' + span(run.ended - run.started);
            notify(run, (run.reported ? 'Completed · ' : 'Process exited · result unknown · ') + ran, now);
            continue;
          }
        }
        const last = run.seen[run.seen.length - 1];
        const forecast = last && estimate(run.seen, last.t);
        if (!forecast || forecast.finish == null) continue;
        for (const [action, kind, due] of plan(run.alerts, forecast.finish, run.started, now, world.connected)) {
          if (action === 'cancel') delete run.pending[kind];
          else if (action === 'schedule') run.pending[kind] = { at: due, text: message(kind, forecast, now, world.connected, true) };
          else { delete run.pending[kind]; notify(run, message(kind, forecast, now, world.connected, false), now); }
        }
      }
    }
  }

  // Rows are built once per scenario and updated in place, so a click or the keyboard
  // focus is never lost to a redraw.
  function build() {
    els.rows.replaceChildren(...world.runs.map((run) => {
      const row = document.createElement('article');
      row.className = 'run';
      row.innerHTML = '<header><h4></h4><span class="badge"></span><span class="where"></span></header>'
        + '<div class="status"><div class="bar"><i></i></div><button type="button" class="line"></button><span class="line" hidden></span></div><dl hidden></dl>';
      row.querySelector('h4').textContent = run.name;
      row.querySelector('.where').textContent = `gpu-box · PID ${4100 + run.id * 211}`;
      const button = row.querySelector('button');
      button.addEventListener('click', () => { world.open = world.open === run.id ? null : run.id; render(); });
      run.view = { badge: row.querySelector('.badge'), fill: row.querySelector('.bar i'), button, text: row.querySelector('span.line'), list: row.querySelector('dl') };
      return row;
    }));
  }

  function render() {
    const now = world.now, alive = world.connected;
    els.time.textContent = clock(now);
    els.link.textContent = alive ? 'Live' : 'Offline';
    els.link.dataset.state = alive ? 'live' : 'offline';
    els.host.dataset.state = alive ? 'live' : 'offline';
    els.cut.textContent = alive ? 'Cut the connection' : 'Reconnect';
    els.play.textContent = world.playing ? 'Pause' : 'Play';
    for (const run of world.runs) {
      const view = run.view, last = run.seen[run.seen.length - 1];
      const forecast = !run.known && last ? estimate(run.seen, last.t) : null;
      const badge = run.known ? [run.reported ? 'Completed' : 'Exited', 'done'] : alive ? ['Running', 'live'] : ['Unverified', 'warn'];
      view.badge.textContent = badge[0];
      view.badge.dataset.kind = badge[1];
      view.fill.style.width = (run.known ? 100 : Math.min(99, (forecast ? forecast.fraction : 0) * 100)) + '%';
      view.button.hidden = run.known || !forecast;
      view.text.hidden = !run.known;
      const open = world.open === run.id && !view.button.hidden;
      view.list.hidden = !open;
      if (run.known) {
        view.text.textContent = (run.reported ? 'Completed' : 'Process exited · result unknown') + ' · ran ' + span(run.ended - run.started);
        continue;
      }
      if (!forecast) continue;
      view.button.textContent = line(forecast, now, alive);
      view.button.dataset.alive = alive;
      view.button.setAttribute('aria-expanded', open);
      if (open) {
        view.list.replaceChildren(...details(forecast, now, alive).flatMap(([label, value]) => {
          const dt = document.createElement('dt'), dd = document.createElement('dd');
          dt.textContent = label;
          dd.textContent = value;
          return [dt, dd];
        }));
      }
    }
    const shown = world.feed.map((item) => item.at + item.text).join('|');
    if (shown === els.feed.dataset.shown) return;
    els.feed.dataset.shown = shown;
    if (!world.feed.length) {
      els.feed.innerHTML = '<li class="empty">Nothing delivered yet. Reminders appear here when macOS would show them.</li>';
      return;
    }
    els.feed.replaceChildren(...world.feed.map((item) => {
      const entry = document.createElement('li');
      entry.innerHTML = '<b></b><time></time><p></p>';
      entry.querySelector('b').textContent = item.title;
      entry.querySelector('time').textContent = clock(item.at);
      entry.querySelector('p').textContent = item.text;
      return entry;
    }));
  }

  function tick() {
    if (!world.playing) return;
    step(world.speed / 4);
    render();
  }

  root.querySelectorAll('[data-scenario]').forEach((tab) => tab.addEventListener('click', () => start(tab.dataset.scenario)));
  root.querySelector('[role=tablist]').addEventListener('keydown', (event) => {
    if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return;
    const tabs = [...root.querySelectorAll('[data-scenario]')];
    const next = tabs[(tabs.findIndex((tab) => tab.dataset.scenario === world.name) + (event.key === 'ArrowRight' ? 1 : tabs.length - 1)) % tabs.length];
    next.focus();
    start(next.dataset.scenario);
  });
  els.play.addEventListener('click', () => { world.playing = !world.playing; render(); });
  els.cut.addEventListener('click', () => { world.connected = !world.connected; world.cutAt = null; step(0); render(); });
  root.querySelector('[data-skip]').addEventListener('click', () => { step(600); render(); });
  root.querySelector('[data-restart]').addEventListener('click', () => start(world.name));

  start('steady');
  timer = setInterval(tick, 250);
  document.addEventListener('visibilitychange', () => {
    clearInterval(timer);
    if (!document.hidden) timer = setInterval(tick, 250);
  });
})();
