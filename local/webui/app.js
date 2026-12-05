/* Qwen4 Console — polls /api/state, draws the live chart, drives the probe. */
(() => {
  'use strict';

  const POLL_MS = 1200;
  const MAX_POINTS = 150;          // 150 × 1.2 s ≈ 3 min

  const I18N = {
    el: {
      state_down: 'offline', state_ok: 'έτοιμο', state_idle: 'αδρανές',
      generating: 'γράφει…', engine: 'Engine', model: 'Μοντέλο', quant: 'Quant',
      context: 'Context', slots: 'Slots', mtp: 'MTP draft', port: 'Port',
      decode: 'decode', prefill: 'prefill', peak: 'peak', ttft: 'TTFT',
      gpu: 'GPU', power: 'power', temp: 'temp', util: 'util', clocks: 'clocks',
      prompt_eval: 'prompt eval', mtp_accept: 'MTP accept', tokens_generated: 'tokens',
      requests: 'requests', throughput: 'Throughput', context_use: 'Context & KV',
      max_prompt: 'max prompt', cached: 'cached', decodes: 'decodes', drafts: 'drafts',
      current_req: 'Τρέχον αίτημα', prompt_tok: 'prompt tokens', gen_tok: 'generated',
      elapsed: 'elapsed',
      current_hint: 'Εμφανίζεται μόνο όσο τρέχει αίτημα· τα νούμερα έρχονται από τους counters του engine.',
      recent: 'Πρόσφατα αιτήματα', time: 'Ώρα', accept: 'accept',
      no_req: 'Κανένα αίτημα ακόμη — τρέξε ένα από κάτω ή στείλε από το Hermes.',
      probe: 'Δοκιμή ταχύτητας', probe_ph: 'Γράψε μια παράγραφο για τους φάρους…',
      thinking: 'thinking', max_tokens: 'max tokens', run: 'Εκτέλεση', stop: 'Στοπ',
      refresh: 'ανανέωση', engine_ui: 'Engine UI',
    },
    en: {
      state_down: 'offline', state_ok: 'ready', state_idle: 'idle',
      generating: 'generating…', engine: 'Engine', model: 'Model', quant: 'Quant',
      context: 'Context', slots: 'Slots', mtp: 'MTP draft', port: 'Port',
      decode: 'decode', prefill: 'prefill', peak: 'peak', ttft: 'TTFT',
      gpu: 'GPU', power: 'power', temp: 'temp', util: 'util', clocks: 'clocks',
      prompt_eval: 'prompt eval', mtp_accept: 'MTP accept', tokens_generated: 'tokens',
      requests: 'requests', throughput: 'Throughput', context_use: 'Context & KV',
      max_prompt: 'max prompt', cached: 'cached', decodes: 'decodes', drafts: 'drafts',
      current_req: 'Current request', prompt_tok: 'prompt tokens', gen_tok: 'generated',
      elapsed: 'elapsed',
      current_hint: 'Only shown while a request is in flight; numbers come from the engine counters.',
      recent: 'Recent requests', time: 'Time', accept: 'accept',
      no_req: 'No requests yet — run one below, or send from Hermes.',
      probe: 'Speed test', probe_ph: 'Write a paragraph about lighthouses…',
      thinking: 'thinking', max_tokens: 'max tokens', run: 'Run', stop: 'Stop',
      refresh: 'refresh', engine_ui: 'Engine UI',
    },
  };

  const S = { lang: 'el', state: null, dec: [], pre: [], peak: 0, lastAt: 0, probe: null };

  const $ = (id) => document.getElementById(id);
  const num = (v, d = 0) => (v === null || v === undefined || Number.isNaN(v) ? '—' : Number(v).toFixed(d));
  const int = (v) => (v === null || v === undefined || Number.isNaN(v) ? '—' : Math.round(v).toLocaleString('en-US'));
  const gb = (mib) => (mib / 1024).toFixed(1);
  const clock = (ts) => new Date(ts * 1000).toLocaleTimeString('el-GR', { hour12: false });
  const ago = (s) => (s < 60 ? `${Math.round(s)}s` : s < 3600 ? `${Math.floor(s / 60)}m ${Math.round(s % 60)}s` : `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`);

  /* ── i18n ───────────────────────────────────────────── */
  function applyLang(lang) {
    S.lang = lang;
    document.documentElement.lang = lang;
    const dict = I18N[lang];
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.dataset.i18n;
      if (dict[key]) el.textContent = dict[key];
    });
    document.querySelectorAll('[data-i18n-ph]').forEach((el) => {
      const key = el.dataset.i18nPh;
      if (dict[key]) el.placeholder = dict[key];
    });
    $('btn-lang').textContent = lang === 'el' ? 'EN' : 'EL';
    localStorage.setItem('qwen4.lang', lang);
    if (S.state) render(S.state);
  }

  /* ── theme ──────────────────────────────────────────── */
  function applyTheme(theme) {
    document.documentElement.dataset.theme = theme;
    $('btn-theme').querySelector('use').setAttribute('href', `icons.svg#i-${theme === 'dark' ? 'sun' : 'moon'}`);
    localStorage.setItem('qwen4.theme', theme);
  }

  /* ── sparkline + chart ──────────────────────────────── */
  function sparkPath(values, w, h, pad = 3) {
    if (values.length < 2) return { line: '', area: '' };
    const max = Math.max(...values, 1) * 1.12;
    const step = w / (MAX_POINTS - 1);
    const pts = values.map((v, i) => {
      const x = w - (values.length - 1 - i) * step;
      const y = h - pad - (v / max) * (h - pad * 2);
      return [x, y];
    });
    const line = pts.map((p, i) => `${i ? 'L' : 'M'}${p[0].toFixed(1)} ${p[1].toFixed(1)}`).join(' ');
    const area = `${line} L${pts[pts.length - 1][0].toFixed(1)} ${h} L${pts[0][0].toFixed(1)} ${h} Z`;
    return { line, area };
  }

  function drawSpark() {
    const w = 300, h = 56;
    const { line, area } = sparkPath(S.dec.slice(-MAX_POINTS), w, h);
    $('spark-decode').querySelector('.spark-line').setAttribute('d', line || '');
    $('spark-decode').querySelector('.spark-area').setAttribute('d', area || '');
  }

  function drawChart() {
    const w = 720, h = 200;
    const all = [...S.dec, ...S.pre];
    const max = Math.max(...all, 10) * 1.15;
    const grid = $('chart-grid');
    if (!grid.childElementCount) {
      for (let i = 0; i <= 4; i++) {
        const y = 8 + (i * (h - 20)) / 4;
        const ln = document.createElementNS('http://www.w3.org/2000/svg', 'line');
        ln.setAttribute('x1', 0); ln.setAttribute('x2', w);
        ln.setAttribute('y1', y); ln.setAttribute('y2', y);
        grid.appendChild(ln);
      }
    }
    const path = (vals) => {
      if (vals.length < 2) return '';
      const step = w / (MAX_POINTS - 1);
      return vals.map((v, i) => {
        const x = w - (vals.length - 1 - i) * step;
        const y = h - 10 - (v / max) * (h - 24);
        return `${i ? 'L' : 'M'}${x.toFixed(1)} ${y.toFixed(1)}`;
      }).join(' ');
    };
    $('line-decode').setAttribute('d', path(S.dec));
    $('line-prefill').setAttribute('d', path(S.pre));
    $('axis-max').textContent = `${max.toFixed(0)} tok/s`;
    $('axis-min').textContent = '0';
  }

  /* ── render ─────────────────────────────────────────── */
  function render(s) {
    S.state = s;
    S.lastAt = Date.now();
    const m = s.metrics || {};
    const g = s.gpu || {};
    const e = s.engine || {};
    const busy = !!s.busy;

    const pill = $('pill-engine');
    pill.dataset.state = s.ok ? (busy ? 'ok' : 'idle') : 'down';
    pill.querySelector('span').textContent = s.ok
      ? (busy ? I18N[S.lang].generating : I18N[S.lang].state_idle)
      : I18N[S.lang].state_down;

    $('chip-uptime').textContent = s.ok ? ago(s.uptime) : '—';

    const alias = e.name || e.alias || '—';
    $('f-model').textContent = alias;
    $('f-model').title = e.path || '';
    $('f-model-foot').textContent = alias;
    $('brand-sub').textContent = s.ok ? `llama.cpp · ${alias} · RTX 3090` : 'llama.cpp · offline';
    $('f-quant').textContent = (e.ftype || '—').toUpperCase();
    $('f-ctx').textContent = e.n_ctx ? int(e.n_ctx) : '—';
    $('f-slots').textContent = e.slots ?? '—';
    $('f-mtp').textContent = m.spec_decode_num_drafts_total > 0
      ? `${m.spec_decode_num_accepted_tokens_total || 0} / ${m.spec_decode_num_drafts_total || 0}`
      : (e.speculative ? 'spec' : '—');

    const curRow = s.current;
    const liveDec = curRow && curRow.gen_s > 0.15 ? curRow.gen_tokens / curRow.gen_s : 0;
    // Token counters are only published when a request ends, so while generating we show an
    // estimate: live decode steps/s × average generated tokens per step.
    const estDec = s.busy && s.live ? s.live.decode_est : 0;
    const dec = estDec || liveDec || m.predicted_tokens_seconds || 0;
    const pre = m.prompt_tokens_seconds || 0;
    if (s.ok && dec > 0) S.dec.push(dec); else S.dec.push(0);
    if (s.ok && pre > 0) S.pre.push(pre); else S.pre.push(0);
    if (S.dec.length > MAX_POINTS) S.dec.shift();
    if (S.pre.length > MAX_POINTS) S.pre.shift();
    if (dec > S.peak) S.peak = dec;

    const [heroInt, heroDec] = num(dec, 1).split('.');
    $('v-decode').innerHTML = `${heroInt}<span class="hero-dec">.${heroDec || '0'}</span>`;
    drawSpark();
    drawChart();

    const lastRow = (s.history && s.history[0]) || null;
    $('f-peak').textContent = S.peak > 0 ? `${num(S.peak, 1)} tok/s` : '—';
    $('f-prefill').textContent = pre > 0 ? `${int(pre)} tok/s` : '—';
    $('f-ttft').textContent = lastRow && lastRow.prompt_s > 0 ? `${(lastRow.prompt_s * 1000).toFixed(0)} ms` : '—';

    $('t-prefill').textContent = int(pre);
    const draft = m.spec_decode_num_draft_tokens_total || 0;
    const acc = m.spec_decode_num_accepted_tokens_total || 0;
    $('t-accept').textContent = draft > 0 ? num((100 * acc) / draft, 1) : '—';
    $('t-tokens').textContent = int(m.tokens_predicted_total || 0);
    $('t-tokens-note').textContent = m.prompt_tokens_total ? `${int(m.prompt_tokens_total)} prompt` : '—';
    $('t-requests').textContent = int(m.requests_processing || 0);
    $('t-requests-note').textContent = m.requests_deferred ? `${int(m.requests_deferred)} deferred` : 'live';

    if (g.vram_used) {
      $('f-vram').textContent = gb(g.vram_used);
      $('f-vram-total').textContent = gb(g.vram_total);
      const pct = Math.min(100, (100 * g.vram_used) / g.vram_total);
      const bar = $('m-vram');
      bar.style.width = `${pct}%`;
      bar.dataset.warn = pct > 96 ? '1' : '0';
      $('f-power').textContent = `${num(g.power, 0)} W`;
      $('f-temp').textContent = `${num(g.temp, 0)} °C`;
      $('f-util').textContent = `${num(g.util, 0)} %`;
      $('f-clocks').textContent = `${num(g.clock_sm, 0)} / ${num(g.clock_mem, 0)} MHz`;
      $('chip-gpu-name').textContent = (g.name || '').replace('NVIDIA GeForce ', '');
    } else {
      $('f-vram').textContent = '—';
    }

    const nctx = e.n_ctx || 65536;
    const slot = e.slot || {};
    const maxtok = Math.max(m.n_tokens_max || 0, slot.prompt_tokens || 0);
    const kvPct = Math.min(100, (100 * maxtok) / nctx);
    $('m-kv').style.width = `${kvPct}%`;
    $('m-kv').dataset.warn = kvPct > 90 ? '1' : '0';
    $('chip-kv').textContent = `${num(kvPct, 1)}% of ${int(nctx)}`;
    $('f-maxtok').textContent = int(maxtok);
    $('f-cached').textContent = int(slot.cache_tokens ?? m.prompt_tokens_cached_total ?? 0);
    $('f-ndecode').textContent = int(m.n_decode_total || 0);
    $('f-drafts').textContent = draft ? int(draft) : '—';

    const cur = s.current;
    const ratio = s.live ? s.live.tokens_per_step : 1.9;
    $('c-prompt').textContent = cur ? int(cur.prompt_tokens) : '—';
    $('c-gen').textContent = cur
      ? (cur.gen_tokens ? int(cur.gen_tokens) : (cur.steps ? '~' + int(cur.steps * ratio) : '0'))
      : '—';
    $('c-decode').textContent = cur && cur.gen_s > 0 ? `${num(cur.gen_tokens / cur.gen_s, 1)} tok/s` : '—';
    $('c-elapsed').textContent = cur ? ago(Math.max(0, Date.now() / 1000 - cur.at)) : '—';

    renderHistory(s.history || []);
    updateProbeChip(dec);
  }

  function renderHistory(rows) {
    const body = $('hist-body');
    $('chip-count').textContent = rows.length;
    if (!rows.length) {
      body.innerHTML = `<tr class="empty"><td colspan="6">${I18N[S.lang].no_req}</td></tr>`;
      return;
    }
    body.innerHTML = rows.map((r) => {
      const hot = r.decode_tps && r.decode_tps > 100 ? ' class="num hot"' : ' class="num"';
      return `<tr>
        <td class="num">${clock(r.at)}</td>
        <td class="num">${int(r.prompt_tokens)}</td>
        <td class="num">${int(r.gen_tokens)}</td>
        <td${hot}>${r.decode_tps ? num(r.decode_tps, 1) : '—'}</td>
        <td class="num">${r.prefill_tps ? int(r.prefill_tps) : '—'}</td>
        <td class="num">${r.accept !== null && r.accept !== undefined ? num(r.accept, 0) + '%' : '—'}</td>
      </tr>`;
    }).join('');
  }

  function updateProbeChip(dec) {
    const chip = $('chip-probe');
    if (!S.probe) { chip.hidden = true; return; }
    chip.hidden = false;
    chip.textContent = `${num(dec, 1)} tok/s · ${S.probe.tokens} tok`;
  }

  /* ── poll ───────────────────────────────────────────── */
  let inflight = false;
  async function poll() {
    if (inflight) return;
    inflight = true;
    try {
      const res = await fetch('api/state', { cache: 'no-store' });
      if (res.ok) render(await res.json());
    } catch (err) {
      const pill = $('pill-engine');
      pill.dataset.state = 'down';
      pill.querySelector('span').textContent = I18N[S.lang].state_down;
    } finally {
      inflight = false;
      const age = S.lastAt ? (Date.now() - S.lastAt) / 1000 : 0;
      $('poll-age').textContent = S.lastAt ? `(${num(age, 0)}s)` : '';
    }
  }

  /* ── probe ──────────────────────────────────────────── */
  async function runProbe() {
    const prompt = $('probe-in').value.trim();
    if (!prompt || S.probe) return;
    const think = $('probe-think').checked;
    const maxTok = Math.max(16, Math.min(4096, parseInt($('probe-max').value, 10) || 300));
    const out = $('probe-out');
    out.hidden = false;
    out.textContent = '';
    S.probe = { tokens: 0, text: '', started: Date.now() };
    $('probe-run').disabled = true;
    $('probe-stop').hidden = false;
    const ctrl = new AbortController();
    S.probe.ctrl = ctrl;
    try {
      const res = await fetch('api/probe', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        signal: ctrl.signal,
        body: JSON.stringify({
          messages: [{ role: 'user', content: prompt }],
          max_tokens: maxTok,
          stream: true,
          temperature: think ? 1.0 : 0.7,
          top_p: think ? 0.95 : 0.8,
          top_k: 20,
          chat_template_kwargs: { enable_thinking: think },
        }),
      });
      if (!res.ok) {
        const err = await res.text();
        out.textContent = `HTTP ${res.status}\n${err}`;
        throw new Error(err);
      }
      const reader = res.body.getReader();
      const dec = new TextDecoder();
      let buf = '';
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        buf += dec.decode(value, { stream: true });
        const lines = buf.split('\n');
        buf = lines.pop() || '';
        for (const line of lines) {
          const t = line.trim();
          if (!t.startsWith('data:')) continue;
          const payload = t.slice(5).trim();
          if (!payload || payload === '[DONE]') continue;
          try {
            const j = JSON.parse(payload);
            const d = j.choices?.[0]?.delta || {};
            const piece = d.content || '';
            if (piece) {
              S.probe.text += piece;
              S.probe.tokens += 1;
              out.textContent = S.probe.text;
              out.scrollTop = out.scrollHeight;
            }
          } catch (_) { /* partial frame */ }
        }
      }
    } catch (err) {
      if (err.name !== 'AbortError') out.textContent += `\n[σφάλμα] ${err.message}`;
    } finally {
      const secs = (Date.now() - S.probe.started) / 1000;
      const note = S.probe.tokens > 0
        ? `\n\n— ${S.probe.tokens} chunks σε ${num(secs, 1)} s ≈ ${num((S.probe.tokens / secs) * (1 / 1), 1)} frames/s (πραγματικό decode: δες το spark)`
        : '\n\n— ακυρώθηκε';
      out.textContent += note;
      S.probe = null;
      $('probe-run').disabled = false;
      $('probe-stop').hidden = true;
      $('chip-probe').hidden = true;
    }
  }

  /* ── wire up ────────────────────────────────────────── */
  applyTheme(localStorage.getItem('qwen4.theme') || 'dark');
  applyLang(localStorage.getItem('qwen4.lang') || 'el');
  $('btn-theme').addEventListener('click', () => applyTheme(document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark'));
  $('btn-lang').addEventListener('click', () => applyLang(S.lang === 'el' ? 'en' : 'el'));
  $('btn-refresh').addEventListener('click', poll);
  $('probe-run').addEventListener('click', runProbe);
  $('probe-stop').addEventListener('click', () => S.probe?.ctrl?.abort());
  $('probe-in').addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); runProbe(); }
  });
  $('f-port').textContent = location.port || '80';
  $('chip-window').textContent = `${Math.round((MAX_POINTS * POLL_MS) / 60000)} min`;

  poll();
  setInterval(poll, POLL_MS);
})();
