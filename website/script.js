(() => {
  window.vibediff = true;
  const root = document.documentElement;
  const $ = (q, el = document) => el.querySelector(q);
  const $$ = (q, el = document) => [...el.querySelectorAll(q)];
  const moves = root.classList.contains("anim");

  // Accounts
  const pick = $(".pick"), rows = $$("[role=radio]", pick), acct = $(".acct");
  let touched = false;
  function choose(i, focus) {
    rows.forEach((row, k) => { row.setAttribute("aria-checked", k === i); row.tabIndex = k === i ? 0 : -1; });
    pick.style.setProperty("--i", i);
    const badge = $(".badge", acct);
    badge.className = "badge " + rows[i].dataset.kind;
    badge.textContent = rows[i].dataset.letter;
    $("b", acct).textContent = $(".name", rows[i]).textContent;
    acct.classList.remove("swap"); void acct.offsetWidth; acct.classList.add("swap");
    if (focus) rows[i].focus();
  }
  rows.forEach((row, i) => {
    row.addEventListener("click", () => { touched = true; choose(i); });
    row.addEventListener("keydown", (e) => {
      const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
      if (!step) return;
      e.preventDefault(); touched = true;
      choose((i + step + rows.length) % rows.length, true);
    });
  });

  // Resolve and Reopen
  const resolve = $(".resolve"), resolved = $(".file .tag");
  resolve.addEventListener("click", () => {
    resolved.hidden = !resolved.hidden;
    resolve.textContent = resolved.hidden ? "Resolve" : "Reopen";
  });

  // Folding a parent, and the merge menu
  $$(".fold, .mbtn").forEach((button) => button.addEventListener("click", () => {
    const open = button.getAttribute("aria-expanded") !== "true";
    button.setAttribute("aria-expanded", open);
    document.getElementById(button.getAttribute("aria-controls")).hidden = !open;
  }));

  // Copy
  const copy = $(".copy");
  if (navigator.clipboard) {
    copy.hidden = false;
    copy.addEventListener("click", () => navigator.clipboard.writeText($(".shell code").textContent + "\n").then(() => {
      copy.textContent = "Copied";
      setTimeout(() => { copy.textContent = "Copy"; }, 1600);
    }));
  }

  if (!moves) return;

  // Typing: every letter keeps its place, the cursor has no width
  function prepare(el) {
    const said = document.createElement("span"), shown = document.createElement("span");
    said.className = "sr"; said.innerHTML = el.innerHTML.replace(/<br[^>]*>/g, " "); said.textContent = said.textContent.replace(/\s+/g, " ");
    shown.setAttribute("aria-hidden", "true");
    shown.append(...el.childNodes);
    const chars = [];
    (function split(node) {
      [...node.childNodes].forEach((child) => {
        if (child.nodeType !== 3) return split(child);
        const letters = [...child.textContent].map((letter) => { const c = document.createElement("span"); c.className = "c"; c.textContent = letter; return c; });
        chars.push(...letters); child.replaceWith(...letters);
      });
    })(shown);
    el.append(said, shown);
    el.typing = { chars, cur: $(".cur", el) };
    chars[0].before(el.typing.cur);
    el.classList.add("typed");
  }
  function type(el, ms, instant) {
    const { chars, cur } = el.typing;
    cancelAnimationFrame(el.frame);
    let shown = 0;
    const show = (n) => { while (shown < n) chars[shown++].classList.add("on"); chars[shown - 1].after(cur); };
    if (instant) { el.classList.remove("typing"); return show(chars.length); }
    el.classList.add("typing");
    const start = performance.now();
    const tick = (now) => {
      show(Math.max(1, Math.min(chars.length, 1 + Math.floor((now - start) / ms * chars.length))));
      if (shown < chars.length) el.frame = requestAnimationFrame(tick); else el.classList.remove("typing");
    };
    el.frame = requestAnimationFrame(tick);
  }
  function untype(el) {
    cancelAnimationFrame(el.frame);
    el.typing.chars.forEach((c) => c.classList.remove("on"));
    el.typing.chars[0].before(el.typing.cur);
  }
  $$("[data-type]").forEach(prepare);

  function count(el, to, ms, instant) {
    cancelAnimationFrame(el.frame);
    if (instant) { el.textContent = to; return; }
    const start = performance.now();
    const tick = (now) => {
      const n = Math.max(0, Math.min(to, Math.ceil((now - start) / ms * to)));
      el.textContent = n;
      if (n < to) el.frame = requestAnimationFrame(tick);
    };
    el.frame = requestAnimationFrame(tick);
  }

  // A scene is a list of [milliseconds, class or function]
  const scenes = {
    hero: (el) => [[0, (i) => type($("h1", el), 1100, i)], [1250, "s1"], [1500, "s2"], [1750, "s3"]],
    window: () => [[0, "s1"], [650, "s2"], [1600, "s3"], [2400, "s4"], [2560, "s5"]],
    accounts: () => [[900, () => { if (!touched) choose(1); }]],
    light: (el) => [[0, "s1"], [0, (i) => count($(".count", el), 35, 900, i)], [1050, "s2"], [1950, "s3"]],
    list: (el) => [[0, "s1"], [0, (i) => badge(1, i)], [220, "s2"], [220, (i) => badge(2, i)], [440, "s3"], [660, "s4"], [1100, "s5"]],
    glance: () => [[0, "s1"], [800, "s2"], [1900, "s3"], [3000, "s4"], [4100, "s5"], [5400, "s6"]],
    diff: () => [[0, "s1"]],
    pulls: () => [[0, "s1"], [1100, "s2"], [1900, "s3"], [2700, "s4"]],
    decide: () => [[500, "s1"], [1000, "s2"], [1700, "s3"], [2400, "s4"], [3000, "s5"], [3600, "s6"]],
    send: (el) => [[300, () => $(".send", el).classList.add("down")], [480, () => $(".send", el).classList.remove("down")], [480, (i) => type($(".line", el), 900, i)]],
    tree: () => [[0, "s1"], [450, "s2"], [1000, "s3"], [1600, "s4"]],
    issue: () => [[0, "s1"], [450, "s2"]],
    issues: (el) => [[350, () => $(".send", el).classList.add("down")], [530, () => $(".send", el).classList.remove("down")],
      [530, "s2"], [690, "s3"], [1140, "s4"], [1300, (i) => type($(".out", el), 1300, i)]],
    end: (el) => [[200, (i) => type($("h2", el), 450, i)]],
  };
  function apply(el, step, instant) {
    if (typeof step[1] === "string") el.classList.add(step[1]); else step[1](instant);
  }
  function play(el, instant) {
    if (el.done || (el.started && !instant)) return;
    el.steps = el.steps || scenes[el.dataset.scene](el);
    el.at = el.at || 0;
    if (instant) {
      (el.timers || []).forEach(clearTimeout);
      el.classList.add("instant");
      while (el.at < el.steps.length) apply(el, el.steps[el.at++], true);
      el.done = true;
      requestAnimationFrame(() => requestAnimationFrame(() => el.classList.remove("instant")));
      return;
    }
    el.started = true;
    el.timers = el.steps.map((step, k) => setTimeout(() => {
      if (el.at !== k) return;
      apply(el, step, false); el.at++;
      if (el.at === el.steps.length) el.done = true;
    }, step[0]));
  }

  const num = $(".mark .num");
  function badge(n) { num.textContent = n; }
  num.textContent = 0;
  const count35 = $(".count");
  pick.classList.add("instant"); choose(0); count35.textContent = 0;
  requestAnimationFrame(() => pick.classList.remove("instant"));

  const dark = new Image();
  dark.src = "media/window-dark.webp"; dark.alt = "";
  $(".stage").prepend(dark);

  const watch = new IntersectionObserver((entries) => entries.forEach((entry) => {
    const el = entry.target;
    if (entry.isIntersecting) {
      if (entry.intersectionRect.height >= Math.min(el.offsetHeight * 0.35, innerHeight * 0.3)) play(el);
    } else if (entry.boundingClientRect.bottom < 0) play(el, true);
  }), { threshold: [0, 0.1, 0.2, 0.35, 0.6] });
  $$("[data-scene]").forEach((el) => watch.observe(el));

  // Send to Claude plays its scene again
  function again(el, typed, from, skip) {
    $(".send", el).addEventListener("click", () => {
      if (!el.done) return;
      el.classList.add("instant");
      el.classList.remove("s2", "s3", "s4");
      untype($(typed, el));
      void el.offsetWidth;
      el.classList.remove("instant");
      el.done = el.started = false; el.at = skip;
      el.steps = scenes[el.dataset.scene](el).map((step) => [Math.max(0, step[0] - from), step[1]]);
      play(el);
    });
  }
  again($(".linear"), ".out", 530, 2);
  again($(".b-send"), ".line", 480, 2);
})();
