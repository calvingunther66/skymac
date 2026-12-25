// The simulations. They act on this page only.
'use strict';
{
  const $ = (s, el = document) => el.querySelector(s), $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const calm = Pixels.calm;
  const sky = new Pixels.Sky($('#sky'));
  $$('.states .cur, .verdicts .cur').forEach((c) => new Pixels.Cursor(c, c.dataset.state));

  /** Gives the keyboard somewhere to go on, if the control it was on is gone. Never takes it from another one. */
  const refocus = (el) => { if (!document.activeElement || document.activeElement === document.body) el.focus({ preventScroll: true }); };

  class Cancelled extends Error {}
  const running = new Set();

  /** One simulated desk with an orange cursor. A run can be stopped at any step. */
  class Desk {
    constructor(id, status) {
      this.el = $('#' + id); this.status = $('#' + status); this.token = 0;
      this.hand = document.createElement('div'); this.hand.className = 'hand'; this.hand.hidden = true;
      this.hand.setAttribute('aria-hidden', 'true');
      const canvas = document.createElement('canvas'); canvas.className = 'cur';
      this.tag = document.createElement('span');
      this.hand.append(canvas, this.tag); this.el.append(this.hand);
      this.cursor = new Pixels.Cursor(canvas, 'acting');
      this.x = this.y = 0;
      this.stopButton = $('[data-stop=' + id + ']');
      this.stopButton?.addEventListener('click', () => this.stop());
    }
    say(text) { this.status.textContent = text; }
    async run(script) {
      this.cancel();
      const token = ++this.token;
      running.add(this); if (this.stopButton) this.stopButton.disabled = false;
      try { await script(token); } catch (e) { if (!(e instanceof Cancelled)) throw e; return; }
      if (token === this.token) this.end();
    }
    end() { running.delete(this); if (this.stopButton) { if (document.activeElement === this.stopButton) this.after?.focus({ preventScroll: true }); this.stopButton.disabled = true; } }
    cancel() { this.token++; this.clear(); this.end(); }
    clear() { $$('.aim,.dip', this.el).forEach((e) => e.classList.remove('aim', 'dip')); this.tag.textContent = ''; }
    stop() {
      if (!running.has(this)) return;
      this.cancel(); this.cursor.set('stopped'); this.onStop?.();
      this.say('Stopped. In the app, this lasts until you ask for something new.');
    }
    wait(ms, token) {
      return new Promise((ok, no) => setTimeout(() => (token === this.token ? ok() : no(new Cancelled())), ms));
    }
    /** The middle of a control, from the desk's own corner. */
    spot(el) {
      const a = this.el.getBoundingClientRect(), b = el.getBoundingClientRect();
      return [b.x - a.x + Math.min(b.width * 0.6, b.width - 10), b.y - a.y + Math.min(b.height * 0.55, b.height - 8)];
    }
    place(x, y) {
      this.x = x; this.y = y;
      // A cell is 2 px here, and never sits between two pixels.
      this.hand.style.transform = 'translate(' + (Math.round(x / 2) * 2 - 2) + 'px,' + (Math.round(y / 2) * 2 - 2) + 'px)';
      this.hand.classList.toggle('flip', x > this.el.clientWidth - 200);
    }
    async go(el, token) {
      const [tx, ty] = this.spot(el), [fx, fy] = [this.x, this.y];
      const time = calm.matches ? 0 : Math.min(900, 340 + Math.hypot(tx - fx, ty - fy) * 1.1);
      const start = performance.now();
      while (time) {
        const t = Math.min(1, (performance.now() - start) / time), k = t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2;
        this.place(fx + (tx - fx) * k, fy + (ty - fy) * k - Math.sin(Math.PI * k) * 18);
        if (t === 1) break;
        await new Promise(requestAnimationFrame);
        if (token !== this.token) throw new Cancelled();
      }
      this.place(tx, ty);
    }
    async aim(el, token) {
      this.clear(); this.cursor.set('acting');
      await this.go(el, token);
      el.classList.add('aim'); this.tag.textContent = el.dataset.name || '';
      await this.wait(calm.matches ? 700 : 420, token);
    }
    async press(el, token, act) {
      await this.aim(el, token);
      const ring = document.createElement('canvas'); ring.className = 'press'; ring.setAttribute('aria-hidden', 'true');
      ring.style.left = this.x - 33 + 'px'; ring.style.top = this.y - 33 + 'px';
      this.el.append(ring); Pixels.ring(ring);
      const box = this.el.getBoundingClientRect(); sky.ripple(box.x + this.x, box.y + this.y);
      el.classList.add('dip');
      await this.wait(160, token);
      el.classList.remove('dip'); act?.();
      await this.wait(calm.matches ? 600 : 380, token);
      this.clear();
    }
    async type(el, text, token) {
      await this.press(el, token);
      el.classList.add('aim');
      const out = $('output', el);
      if (calm.matches) out.textContent = text;
      else for (let i = 1; i <= text.length; i++) { out.textContent = text.slice(0, i); await this.wait(34, token); }
      await this.wait(320, token);
      this.clear();
    }
  }

  // ---- 1. A request, and two pointers ----------------------------------------------------
  const ask = new Desk('ask', 'ask-status');
  const part = (desk, name) => $('[data-c=' + name + ']', desk.el);
  {
    const panel = { cursor: new Pixels.Cursor($('.voice .cur'), 'idle'), said: $('.voice .said'), state: $('.voice .state'), shimmer: new Pixels.Shimmer($('.voice .shimmer')) };
    const sheet = $('.sheet'), slot = part(ask, 'slot');
    ask.after = $('[data-play=ask]');
    const set = (state, said, note) => {
      panel.cursor.set(state); panel.state.textContent = note;
      if (said !== null) panel.said.textContent = said;
      panel.shimmer.set(state === 'thinking');
    };
    const reset = () => {
      sheet.hidden = true; slot.textContent = ''; slot.className = '';
      $$('output', sheet).forEach((o) => { o.textContent = ''; });
      ask.hand.hidden = true;
    };
    ask.onStop = () => set('stopped', null, 'Stopped');
    const script = async (t) => {
      reset(); set('listening', 'What should I do?', 'Listening');
      ask.say('You press the shortcut and speak.');
      await ask.wait(900, t);
      const words = 'Put the dentist in my calendar, Tuesday at nine.'.split(' ');
      for (let i = 1; i <= words.length; i++) { panel.said.textContent = words.slice(0, i).join(' '); await ask.wait(calm.matches ? 60 : 170, t); }
      await ask.wait(700, t);
      set('thinking', null, 'Claude Code is reading Calendar');
      ask.say('Claude Code reads the names of the controls in Calendar.');
      await ask.wait(1500, t);
      set('acting', null, 'Working in Calendar, in the background');
      ask.say('skymac works in Calendar. The window in front is still yours. Draw in it.');
      ask.hand.hidden = false; ask.place(ask.el.clientWidth * 0.3, 330);
      await ask.press(part(ask, 'new'), t, () => { sheet.hidden = false; });
      await ask.type(part(ask, 'title'), 'Dentist', t);
      await ask.type(part(ask, 'when'), 'Tue 9:00', t);
      await ask.press(part(ask, 'add'), t, () => { sheet.hidden = true; slot.textContent = 'Dentist'; slot.className = 'ev new'; });
      await ask.wait(400, t);
      ask.hand.hidden = true;
      set('idle', 'The dentist is in your calendar, Tuesday at nine.', 'Spoken aloud');
      ask.say('The answer is spoken. Nothing here needed your yes, so nothing asked.');
    };
    const play = $('[data-play=ask]');
    play.addEventListener('click', () => ask.run(script).then(() => { play.textContent = 'Play again'; }));

    // Your window. A drawn pointer uses it until yours arrives.
    const pad = $('#pad'), g = pad.getContext('2d');
    let W = 0, H = 0, size = 0, dx = 0, dy = 0;
    // A larger copy, so that a window made small and large again loses nothing.
    const kept = document.createElement('canvas'), k = kept.getContext('2d');
    kept.width = 240; kept.height = 160;
    /** Square cells, as large as the 56 x 34 drawing allows. What is drawn is kept. */
    const fit = () => {
      const box = pad.parentElement, tall = pad.clientHeight, cell = Math.max(3, Math.floor(Math.min(box.clientWidth / 56, tall / 34)));
      const [w, h] = [Math.ceil(box.clientWidth / cell), Math.round(tall / cell)];
      if (w === W && h === H && cell === size) return;
      pad.width = W = w; pad.height = H = h; size = cell; pad.style.width = w * cell + 'px';
      dx = (w - 56) >> 1; dy = h - 34;
      g.drawImage(kept, dx - 92, dy - 63);
    };
    fit(); addEventListener('resize', fit);
    const ink = () => (Pixels.dark.matches ? '#a08cff' : '#5a3de0');
    let last = null, taken = false, caret = [W >> 1, H >> 1];
    const dot = (x, y) => { g.fillStyle = k.fillStyle = ink(); g.fillRect(x, y, 1, 1); k.fillRect(x - dx + 92, y - dy + 63, 1, 1); };
    const line = (a, b) => {
      const n = Math.max(Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1]), 1);
      for (let i = 0; i <= n; i++) dot(Math.round(a[0] + ((b[0] - a[0]) * i) / n), Math.round(a[1] + ((b[1] - a[1]) * i) / n));
    };
    const cell = (e) => { const b = pad.getBoundingClientRect(); return [Math.floor(((e.clientX - b.x) / b.width) * W), Math.floor(((e.clientY - b.y) / b.height) * H)]; };
    pad.addEventListener('pointerdown', (e) => { take(); last = cell(e); line(last, last); pad.setPointerCapture(e.pointerId); });
    pad.addEventListener('pointermove', (e) => { if (!last) return; const now = cell(e); line(last, now); last = now; });
    for (const end of ['pointerup', 'pointercancel']) pad.addEventListener(end, () => { last = null; });
    pad.addEventListener('keydown', (e) => {
      const step = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
      if (!step && e.key !== ' ') return;
      e.preventDefault(); take();
      if (step) caret = [Math.max(0, Math.min(W - 1, caret[0] + step[0])), Math.max(0, Math.min(H - 1, caret[1] + step[1]))];
      dot(...caret);
    });
    $('#pad-clear').addEventListener('click', () => { take(); g.clearRect(0, 0, W, H); k.clearRect(0, 0, 240, 160); });

    // The drawn pointer: a skyline and a moon, one stroke after another.
    const yours = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    yours.setAttribute('class', 'yours'); yours.setAttribute('viewBox', '0 0 20 26'); yours.setAttribute('aria-hidden', 'true');
    yours.innerHTML = '<path d="M2 1.5v19l4.6-4.1 3 7 3.6-1.5-3-6.9h6.3z" fill="#111" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/>';
    ask.el.append(yours);
    const strokes = [
      [[3, 28], [10, 28], [10, 19], [16, 19], [16, 28], [20, 28], [20, 13], [23, 10], [26, 13], [26, 28], [31, 28], [31, 22], [39, 22], [39, 28], [42, 28], [42, 17], [47, 17], [47, 28], [53, 28]],
      [[37, 5], [40, 4], [43, 6], [44, 9], [42, 12], [39, 13], [36, 11], [35, 8], [37, 5]],
      [[12, 22], [13, 22]], [[12, 25], [13, 25]], [[23, 16], [23, 17]], [[23, 21], [23, 22]], [[44, 20], [45, 20]], [[44, 24], [45, 24]],
    ];
    const at = ([x, y]) => [x + dx, y + dy];
    const hover = (x, y) => {
      const a = ask.el.getBoundingClientRect(), b = pad.getBoundingClientRect();
      yours.style.transform = 'translate(' + (b.x - a.x + ((x + 0.5) / W) * b.width - 2) + 'px,' + (b.y - a.y + ((y + 0.5) / H) * b.height - 2) + 'px)';
    };
    const take = () => { taken = true; yours.style.display = 'none'; };
    pad.addEventListener('pointerenter', (e) => { if (e.pointerType === 'mouse') take(); });
    const doodle = async () => {
      hover(...at(strokes[0][0]));
      if (calm.matches) { strokes.forEach((s) => s.forEach((p, i) => i && line(at(s[i - 1]), at(p)))); hover(...at([45, 24])); return; }
      for (const s of strokes) for (let i = 1; i < s.length; i++) {
        const [a, b] = [s[i - 1], s[i]], n = Math.max(Math.abs(b[0] - a[0]), Math.abs(b[1] - a[1]));
        for (let k = 0; k <= n; k++) {
          if (taken) return;
          const p = at([Math.round(a[0] + ((b[0] - a[0]) * k) / n), Math.round(a[1] + ((b[1] - a[1]) * k) / n)]);
          dot(...p); hover(...p);
          await new Promise((r) => setTimeout(r, 70));
        }
      }
    };
    doodle();
    // Once by itself, when it is on screen and motion is welcome.
    const first = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting || calm.matches) return;
      first.disconnect(); play.click();
    }, { threshold: 0.35 });
    first.observe(ask.el);
  }

  // ---- 2. The gate -----------------------------------------------------------------------
  {
    const send = new Desk('send', 'send-status');
    const card = $('.card'), allow = $('#allow'), deny = $('#deny'), fake = $('#fake'), refused = $('.refused'), left = $('.left');
    const answerBox = $('.answer'), play = $('[data-play=send]');
    new Pixels.Cursor($('.card .cur'), 'waiting');
    send.after = play;
    let answer = null, byKey = false;
    const close = () => { card.hidden = true; fake.hidden = true; answer = null; };
    send.onStop = close;
    const question = (t) => new Promise((ok) => {
      card.hidden = false; fake.hidden = false; refused.textContent = '';
      let s = 45;
      left.textContent = s + ' s';
      const timer = setInterval(() => {
        if (t !== send.token) return clearInterval(timer);
        left.textContent = --s + ' s';
        if (s <= 0) answer?.('late');
      }, 1000);
      answer = (yes) => { clearInterval(timer); close(); ok(yes); };
    });
    const script = async (t) => {
      close(); answerBox.hidden = true; $('output', answerBox).textContent = ''; part(send, 'send').textContent = 'Send';
      send.say('You said: “Tell Sam I’ll be there on Friday.”');
      send.hand.hidden = false; send.place(send.el.clientWidth * 0.55, 380);
      send.cursor.set('thinking');
      await send.wait(1300, t);
      await send.press(part(send, 'reply'), t, () => { answerBox.hidden = false; });
      await send.type(part(send, 'text'), 'Hi Sam, I’ll be there on Friday at seven. See you then!', t);
      await send.aim(part(send, 'send'), t);
      send.cursor.set('waiting');
      send.say('The gate stopped it. The message is written and not sent. Your answer decides.');
      const yes = await question(t);
      if (t !== send.token) throw new Cancelled();
      if (yes === true) {
        await send.press(part(send, 'send'), t, () => { part(send, 'send').textContent = 'Sent'; });
        send.say(byKey ? 'Sent. This page takes a key press, so that everyone can try it. The app takes only a real click.' : 'Sent, because you said yes.');
      } else {
        send.clear(); send.cursor.set('idle');
        send.say(yes === 'late' ? 'No answer means no. The message was not sent.' : 'Not sent. Claude is told that you said no, and not to try another way.');
      }
      send.cursor.set('idle');
      refocus(play);
    };
    allow.addEventListener('click', (e) => {
      if (!e.isTrusted) {
        refused.textContent = 'Ignored. A program made that click, not a person.';
        card.classList.remove('no'); void card.offsetWidth; card.classList.add('no');
        return;
      }
      byKey = e.detail === 0;
      answer?.(true);
    });
    deny.addEventListener('click', () => answer?.(false));
    // The same test as in the app: a click that code makes does not count.
    fake.addEventListener('click', () => allow.dispatchEvent(new MouseEvent('click', { bubbles: true })));
    play.addEventListener('click', () => send.run(script).then(() => { play.textContent = 'Play again'; }));
    const first = new IntersectionObserver(([e]) => {
      if (!e.isIntersecting || calm.matches) return;
      first.disconnect(); if (!running.has(send)) play.click();
    }, { threshold: 0.6 });
    first.observe(send.el);

    // The word rules of Gate.swift, for a button outside a dialog.
    const list = (s) => new Set(s.split(' '));
    const risks = [
      ['delete or remove something', list('delete deletes deleted deleting remove removes erase trash bin discard destroy wipe purge clear reset uninstall overwrite replace revoke unsubscribe loschen entfernen eliminar borrar supprimer effacer elimina cancella excluir apagar verwijderen'), ['dont save', 'empty', 'move to trash']],
      ['send or publish something', list('send sends submit post publish tweet share invite call dial facetime senden enviar envoyer invia publicar publier verzenden'), []],
      ['spend money', list('pay buy purchase checkout donate transfer withdraw bid subscribe rent kaufen bezahlen comprar pagar acheter payer acquista paga'), ['check out', 'place order', 'order now', 'place your order', 'add funds']],
      ['agree to or allow something', list('confirm approve authorize authorise allow grant accept agree sign login logout logoff signin signup erlauben aceptar accepter'), ['log in', 'log out', 'turn off', 'trust']],
      ['change this Mac or an app', list('install quit restart shutdown merge deploy disable deactivate'), ['shut down', 'force quit']],
    ];
    const judge = (label) => {
      const words = label.replace(/([a-z0-9])([A-Z])/g, '$1 $2').normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()
        .replace(/['’]/g, '').split(/[^\p{L}\p{N}]+/u).filter(Boolean);
      const text = ' ' + words.join(' ') + ' ';
      if (!words.length) return 'it has no name, so skymac cannot tell what it does';
      const hit = risks.find(([, set, phrases]) => words.some((w) => set.has(w)) || phrases.some((p) => text.includes(' ' + p + ' ')));
      return hit ? 'it may ' + hit[0] : '';
    };
    const input = $('#label'), out = $('#verdict'), face = document.createElement('canvas'), words = document.createElement('span');
    face.setAttribute('aria-hidden', 'true'); out.append(face, words);
    const show = () => {
      const why = judge(input.value);
      Pixels.drawCursor(face, why ? 'waiting' : 'acting', 0);
      words.textContent = why ? 'Asks you, because ' + why + '.' : 'Goes ahead.';
    };
    input.addEventListener('input', show); show();
    $('#tester').addEventListener('submit', (e) => e.preventDefault());
  }

  // ---- 3. Teach once ---------------------------------------------------------------------
  {
    const teach = new Desk('teach', 'teach-status');
    const list = $('#files'), note = $('#note'), move = $('#move'), watch = $('#watch'), use = $('#use'), forget = $('#forget');
    const name = $('#skill-name'), steps = $('#skill-steps'), paper = $('.sheetpaper');
    const example = ['Select the file to sort.', 'Choose the folder “Receipts”.', 'Press “Move”.'];
    steps.value = example.join('\n');
    teach.after = watch;
    const all = ['receipt-bakery.pdf', 'receipt-train.pdf', 'receipt-lamp.pdf', 'receipt-books.pdf', 'receipt-garden.pdf'];
    let files = [], chosen = '', dest = '', recording = false, log = [], count = 0;
    const draw = () => {
      list.replaceChildren(...files.map((f) => {
        const li = document.createElement('li'), b = document.createElement('button');
        b.type = 'button'; b.className = 'ctl'; b.textContent = f; b.dataset.name = 'row “' + f + '”';
        b.setAttribute('aria-pressed', String(f === chosen));
        b.addEventListener('click', () => { pick(f); $('[aria-pressed=true]', list)?.focus(); });
        li.append(b); return li;
      }));
      $$('[data-dest]').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.dest === dest)));
    };
    const refill = () => { while (files.length < 3) files.push(all[count++ % all.length]); };
    const record = (kind, text) => {
      if (!recording) return;
      if (log.at(-1)?.kind === kind) log.pop();
      log.push({ kind, text });
      steps.value = log.map((s) => s.text).join('\n');
      teach.say('Watching. Noted: ' + text);
    };
    const pick = (f) => { chosen = f; draw(); record('file', 'Select the file to sort.'); };
    const choose = (d) => { dest = d; draw(); record('dest', 'Choose the folder “' + d + '”.'); };
    const file = () => {
      if (!chosen || !dest) { if (!running.has(teach) || recording) teach.say('Select a file and a folder first.'); return false; }
      const [f, d] = [chosen, dest];
      files = files.filter((x) => x !== chosen); chosen = ''; dest = ''; note.value = ''; refill(); draw();
      if (recording) { record('move', 'Press “Move”.'); finish(); } else if (!running.has(teach)) teach.say('Moved ' + f + ' to ' + d + '.');
      return [f, d];
    };
    $$('[data-dest]').forEach((b) => b.addEventListener('click', () => choose(b.dataset.dest)));
    move.addEventListener('click', file);
    note.addEventListener('input', () => { if (note.value) record('note', 'Type in the “Note” field. (What you typed was not recorded.)'); });
    note.addEventListener('keydown', (e) => { if (e.key === 'Enter') file(); });

    // While it watches, a hollow cursor follows yours. It presses nothing.
    let target = null;
    const follow = async (t) => {
      while (recording && t === teach.token) {
        if (target) teach.place(teach.x + (target[0] - teach.x) * (calm.matches ? 1 : 0.16), teach.y + (target[1] - teach.y) * (calm.matches ? 1 : 0.16));
        await new Promise(requestAnimationFrame);
      }
    };
    teach.el.addEventListener('pointermove', (e) => { const b = teach.el.getBoundingClientRect(); target = [e.clientX - b.x + 16, e.clientY - b.y + 16]; });
    const finish = () => {
      recording = false; watch.textContent = 'Watch me';
      teach.cancel(); teach.hand.hidden = true;
      paper.classList.remove('empty'); use.disabled = forget.disabled = false;
      if (!name.value) name.value = 'My new skill';
      teach.say('Written down. Read it, change it, then ask for it on the next file.');
      use.focus({ preventScroll: true });
    };
    teach.onStop = () => { recording = false; watch.textContent = 'Watch me'; if (!steps.value) empty(); else { paper.classList.remove('empty'); use.disabled = forget.disabled = false; } };
    watch.addEventListener('click', () => {
      if (recording) return log.length ? finish() : teach.stop();
      teach.cancel(); teach.token++; running.add(teach); teach.stopButton.disabled = false;
      recording = true; log = []; chosen = dest = ''; draw();
      steps.value = ''; name.value = ''; name.placeholder = 'Give it a name';
      paper.classList.add('empty'); use.disabled = forget.disabled = true;
      watch.textContent = 'I’m done';
      teach.hand.hidden = false; teach.cursor.set('watching'); teach.place(teach.el.clientWidth / 2, 60);
      teach.say('Watching. Select a file, choose a folder, and press Move.');
      follow(teach.token);
    });
    const empty = () => {
      name.value = steps.value = ''; name.placeholder = 'No skill'; paper.classList.add('empty'); use.disabled = forget.disabled = true;
    };
    forget.addEventListener('click', () => { teach.cancel(); teach.hand.hidden = true; empty(); teach.say('Deleted. Press “Watch me” to teach another.'); watch.focus(); });

    use.addEventListener('click', () => teach.run(async (t) => {
      const lines = steps.value.split('\n').map((s) => s.trim()).filter(Boolean);
      chosen = dest = ''; draw();
      teach.say('You said: “' + (name.value || 'Do my skill') + '.”');
      teach.hand.hidden = false; teach.cursor.set('thinking'); teach.place(teach.el.clientWidth * 0.75, 300);
      await teach.wait(1200, t);
      let done = null;
      for (const text of lines) {
        const folder = ['Receipts', 'Taxes', 'Photos'].find((d) => text.toLowerCase().includes(d.toLowerCase()));
        teach.say('Step: ' + text);
        if (folder) await teach.press($('[data-dest=' + folder + ']'), t, () => choose(folder));
        else if (/note/i.test(text)) { await teach.press(note, t); teach.say('You did not say what to type this time, so the note stays empty.'); await teach.wait(1400, t); }
        else if (/file|select/i.test(text)) await teach.press($('button', list), t, () => pick(files[0]));
        else if (/move/i.test(text)) {
          if (!chosen || !dest) { teach.cursor.set('waiting'); teach.say('Nothing was moved. The steps do not say which ' + (chosen ? 'folder' : 'file') + '.'); return; }
          await teach.press(move, t, () => { done = file(); });
        } else { teach.say('In the app, Claude reads this line. This page only knows files, folders, Note and Move.'); await teach.wait(2200, t); }
      }
      teach.cursor.set('idle');
      if (done) teach.say('Done. ' + done[0] + ' is in ' + done[1] + '.');
      refocus(use);
    }));
    refill(); draw();
  }

  // ---- 4. History ------------------------------------------------------------------------
  {
    // [minutes it lasts / 10, kind, app, title, lines]
    const day = [
      [5, 'list', 'Mail', 'Inbox', ['Library: a book is due on Monday', 'Studio: new opening hours', 'Ines: photos from Sunday']],
      [4, 'page', 'Browser', 'Trains to Leiden', ['Friday', '8:12, platform 5, arrives 8:47', '8:42, platform 5, arrives 9:17']],
      [7, 'note', 'Notes', 'Kitchen', ['Measure the window', 'Two shelves, 90 cm', 'Ask about the tiles']],
      [5, 'grid', 'Calendar', 'This week', ['Tuesday 9:00, dentist', 'Thursday 10:00, call Ines', 'Friday 11:00, lunch']],
      [8, 'note', 'Editor', 'Draft of the talk', ['Start with the photograph', 'Then the map', 'End on the question from Lyon']],
      [6, 'shop', 'Browser', 'Chairs', ['Low chair in ash, green seat', 'Second-hand, one left', 'Collect in Haarlem']],
      [6, 'grid', 'Sheets', 'Hours', ['Monday 6', 'Tuesday 7.5', 'Wednesday 5']],
      [4, 'list', 'Mail', 'Friday?', ['Sam: are you still on for dinner on Friday?', 'I booked a table at seven', 'You: I’ll be there']],
      [7, 'page', 'Browser', 'How to seal a window', ['Clean the frame first', 'Work from the top corner', 'Leave it for a day']],
      [8, 'note', 'Editor', 'Draft of the talk', ['Start with the map', 'Then the photograph', 'End on the question from Lyon']],
    ];
    const frames = day.flatMap(([n, ...rest], part) => Array.from({ length: n }, () => ({ part, kind: rest[0], app: rest[1], title: rest[2], lines: rest[3] })));
    const facts = {
      train: { part: 1, line: 1, text: 'The 8:12 from platform 5. You had it open at ' },
      chair: { part: 5, line: 0, text: 'The low one in ash with the green seat. You looked at it at ' },
      sam: { part: 7, line: 1, text: 'Friday at seven. Sam wrote it, and you read it at ' },
    };
    const scrub = $('#scrub'), screen = $('#screen'), film = $('#film'), g = film.getContext('2d'), status = $('#history-status');
    const head = new Pixels.Cursor($('#head'), 'remembering');
    const clock = (i) => { const m = 9 * 60 + i * 10; return Math.floor(m / 60) + ':' + String(m % 60).padStart(2, '0'); };
    let now = +scrub.value, mark = null, token = 0;
    const node = (tag, text) => { const e = document.createElement(tag); e.textContent = text; return e; };
    const FW = 19, FH = 13;
    const shades = { list: ['#dfdcfc', '#7c69f2'], page: ['#c3bcfa', '#4159ea'], note: ['#f3f2fd', '#5d50ea'], grid: ['#a9c0ff', '#3a47c9'], shop: ['#b8a8ff', '#4b2fb8'] };
    const drawFilm = () => {
      const w = Math.ceil(film.clientWidth / 4);
      if (film.width !== w) film.width = w;
      g.clearRect(0, 0, w, 18);
      const mid = w / 2;
      const reach = Math.ceil(mid / (FW + 1)) + 1;
      for (let k = -reach; k <= reach; k++) {
        const f = frames[Math.round(now) + k];
        if (!f) continue;
        const x0 = Math.round(mid - FW / 2 + (k + Math.round(now) - now) * (FW + 1)), [paper, ink] = shades[f.kind];
        // Frames further from the playhead have fewer cells left.
        const keep = 1.12 - Math.abs(k + Math.round(now) - now) / (reach * 0.86);
        for (let y = 0; y < FH; y++) for (let x = 0; x < FW; x++) {
          if (keep < Pixels.at(x0 + x, y)) continue;
          let on = y < 2;
          if (!on && y > 2 && y < FH - 1 && x > 0 && x < FW - 1) {
            const row = y % 3 === 1, long = 5 + ((f.part * 7 + y * 5) % 9);
            on = f.kind === 'list' ? (x < 5 ? y % 2 === 0 : row && x > 6 && x < 6 + long)
              : f.kind === 'grid' ? x % 4 === 0 || y % 4 === 0
              : f.kind === 'shop' ? (x > 1 && x < 8 && y > 3 && y < 11) || (row && x > 9)
              : f.kind === 'page' ? row && x > 1 && x < 5 + long : row && x > 3 && x < 4 + long;
          }
          g.fillStyle = on ? ink : paper; g.fillRect(x0 + x, y, 1, 1);
        }
      }
    };
    let shown = '';
    const show = () => {
      const i = Math.round(now), f = frames[i], key = i + '/' + (mark ?? '');
      if (key !== shown) {
        shown = key;
        const bar = document.createElement('header'), body = document.createElement('div');
        bar.append(node('b', f.app), node('span', f.title), node('time', clock(i)));
        f.lines.forEach((l, n) => { const p = document.createElement('p'); p.append(mark === n ? node('mark', l) : l); body.append(p); });
        screen.replaceChildren(bar, body);
        scrub.value = i; scrub.setAttribute('aria-valuetext', clock(i) + ', ' + f.app + ', ' + f.title);
      }
      drawFilm();
    };
    scrub.addEventListener('input', () => { token++; mark = null; now = +scrub.value; show(); status.textContent = 'An invented day, not a real recording.'; });
    $$('[data-find]').forEach((b) => b.addEventListener('click', async () => {
      const mine = ++token, fact = facts[b.dataset.find], to = frames.findIndex((f) => f.part === fact.part) + 1, from = now;
      mark = null; status.textContent = 'Claude searches the text of the day.';
      const time = calm.matches ? 0 : 500 + Math.abs(to - from) * 28, start = performance.now();
      while (time) {
        const t = Math.min(1, (performance.now() - start) / time);
        now = from + (to - from) * (t < 0.5 ? 2 * t * t : 1 - (2 - 2 * t) ** 2 / 2); show();
        if (t === 1) break;
        await new Promise(requestAnimationFrame);
        if (mine !== token) return;
      }
      now = to; mark = fact.line; show();
      status.textContent = fact.text + clock(to) + '. In the app, the text it found is sent to Claude.';
    }));
    new ResizeObserver(() => drawFilm()).observe(film);
    show();
  }

  // ---- Everywhere ------------------------------------------------------------------------
  let escaped = 0;
  addEventListener('keydown', (e) => {
    if (e.key !== 'Escape') { escaped = 0; return; }
    if (e.timeStamp - escaped < 700) { [...running].forEach((d) => d.stop()); escaped = 0; } else escaped = e.timeStamp;
  });
  $('#copy').addEventListener('click', async (e) => {
    const b = e.currentTarget;
    try { await navigator.clipboard.writeText($('#commands').textContent); b.textContent = 'Copied'; } catch {
      getSelection().selectAllChildren($('#commands')); b.textContent = 'Selected';
    }
    setTimeout(() => { b.textContent = 'Copy'; }, 1800);
  });
}
