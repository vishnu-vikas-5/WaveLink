// Launch loader (counts 0 to 100, then fades) and the slow, staggered entrance of sections.
// Nothing here talks to the network; it only animates the window.
(function () {
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const root = document.documentElement;
  const loader = document.getElementById("wl-loader");
  const num = document.getElementById("wl-num");
  const fill = document.getElementById("wl-fill");
  const STEP = 220; // ms between sections

  function reveal() {
    document.querySelectorAll("[data-stagger]").forEach((group, g) => {
      Array.from(group.children).forEach((el, i) => {
        el.style.transitionDelay = reduce ? "0ms" : `${g * 120 + i * STEP}ms`;
        el.addEventListener("transitionend", () => (el.style.transitionDelay = ""), { once: true });
      });
      requestAnimationFrame(() => group.classList.add("in"));
    });
  }

  function finish() {
    if (!loader) return reveal();
    loader.classList.add("done");
    setTimeout(() => { root.classList.remove("wl-loading"); }, 650);
    setTimeout(reveal, 250);
  }

  if (reduce || !loader) {
    root.classList.remove("wl-loading");
    reveal();
    return;
  }
  const total = 1800;
  const t0 = performance.now();
  const ease = (x) => 1 - Math.pow(1 - x, 3);
  (function tick(now) {
    const p = Math.min(1, (now - t0) / total);
    const v = Math.round(ease(p) * 100);
    num.textContent = String(v);
    fill.style.width = v + "%";
    if (p < 1) requestAnimationFrame(tick);
    else setTimeout(finish, 180);
  })(t0);
})();
