document.documentElement.classList.add("js");

// Clips play while they can be seen, unless the visitor paused them or asks for less motion.
const still = matchMedia("(prefers-reduced-motion: reduce)");
const seen = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (!isIntersecting) target.pause();
    else if (!target.dataset.paused) target.play().catch(() => {});
  }
}, { threshold: 0.35 });

for (const video of document.querySelectorAll("video")) {
  if (still.matches) video.dataset.paused = "yes";
  const button = document.createElement("button");
  button.type = "button";
  button.className = "play";
  const name = () => { button.textContent = video.paused ? "Play" : "Pause"; };
  const toggle = () => {
    if (video.paused) {
      delete video.dataset.paused;
      video.play();
    } else {
      video.dataset.paused = "yes";
      video.pause();
    }
  };
  button.addEventListener("click", toggle);
  video.addEventListener("click", toggle);
  video.addEventListener("play", name);
  video.addEventListener("pause", name);
  name();
  video.after(button);
  seen.observe(video);
}

const tabs = [...document.querySelectorAll("[role=tab]")];
const panel = (tab) => document.getElementById(tab.getAttribute("aria-controls"));

function choose(tab) {
  for (const other of tabs) {
    const isChosen = other === tab;
    other.setAttribute("aria-selected", isChosen);
    other.tabIndex = isChosen ? 0 : -1;
    panel(other).classList.toggle("shown", isChosen);
  }
  panel(tab).querySelector("video").currentTime = 0;
}

for (const [index, tab] of tabs.entries()) {
  tab.addEventListener("click", () => choose(tab));
  tab.addEventListener("keydown", (event) => {
    const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[event.key];
    if (!step) return;
    event.preventDefault();
    const next = tabs[(index + step + tabs.length) % tabs.length];
    choose(next);
    next.focus();
  });
}
choose(tabs[0]);

for (const button of document.querySelectorAll(".copy")) {
  button.hidden = false;
  button.addEventListener("click", async () => {
    await navigator.clipboard.writeText(button.parentElement.querySelector("code").textContent);
    button.textContent = "Copied";
    setTimeout(() => { button.textContent = "Copy"; }, 2000);
  });
}

const bar = document.querySelector(".top");
const mark = () => bar.classList.toggle("stuck", scrollY > 8);
addEventListener("scroll", mark, { passive: true });
mark();

const menu = document.querySelector(".menu");
const sections = document.getElementById("sections");
const open = (isOpen) => {
  sections.classList.toggle("open", isOpen);
  menu.setAttribute("aria-expanded", isOpen);
};
menu.hidden = false;
menu.addEventListener("click", () => open(menu.getAttribute("aria-expanded") !== "true"));
sections.addEventListener("click", (event) => { if (event.target.closest("a")) open(false); });
addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || menu.getAttribute("aria-expanded") !== "true") return;
  open(false);
  menu.focus();
});
addEventListener("click", (event) => { if (!event.target.closest(".bar")) open(false); });

// The link of the section that crosses the middle of the window is marked.
const links = new Map([...sections.querySelectorAll("a[href^='#']")].map((link) => [link.hash.slice(1), link]));
const reading = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (isIntersecting) links.get(target.id).setAttribute("aria-current", "true");
    else links.get(target.id).removeAttribute("aria-current");
  }
}, { rootMargin: "-45% 0px -55% 0px" });
for (const id of links.keys()) reading.observe(document.getElementById(id));

// The bars grow and the number counts up once, when the figures come into view.
const figures = document.querySelector(".bars");
const count = document.querySelector(".count");
new IntersectionObserver((entries, watch) => {
  if (!entries[0].isIntersecting) return;
  watch.disconnect();
  figures.classList.add("seen");
  if (still.matches) return;
  const to = Number(count.dataset.to);
  const start = performance.now();
  const tick = (now) => {
    const part = Math.min(1, (now - start) / 1000);
    count.textContent = Math.round(to * (1 - (1 - part) ** 3));
    if (part < 1) requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
  setTimeout(() => { count.textContent = to; }, 1100);
}, { threshold: 0.4 }).observe(figures);

// What is marked "watch" starts hidden and gets "seen" once, when it scrolls into view.
if (!still.matches) {
  const appear = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      if (!isIntersecting) continue;
      appear.unobserve(target);
      target.classList.add("seen");
      target.dispatchEvent(new Event("seen"));
    }
  }, { threshold: 0.2 });
  for (const [index, item] of [...document.querySelectorAll(".limits li")].entries()) item.style.setProperty("--i", index);

  const demo = document.querySelector(".demo");
  const replay = demo.querySelector(".replay");
  let counting;
  const tally = () => {
    clearTimeout(counting);
    const numbers = [...demo.querySelectorAll("[data-to]")];
    for (const number of numbers) number.textContent = 0;
    const step = () => {
      const behind = numbers.filter((number) => Number(number.textContent) < Number(number.dataset.to));
      for (const number of behind) number.textContent = Number(number.textContent) + 1;
      if (behind.length) counting = setTimeout(step, 90);
    };
    counting = setTimeout(step, 3300);
  };
  demo.addEventListener("seen", tally);
  replay.hidden = false;
  replay.addEventListener("click", () => {
    demo.classList.remove("seen");
    demo.offsetWidth;
    demo.classList.add("seen");
    tally();
  });

  for (const item of document.querySelectorAll(".shot, .limits, .demo")) {
    item.classList.add("watch");
    appear.observe(item);
  }
}
