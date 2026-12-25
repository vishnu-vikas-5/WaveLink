// WaveLink site motion: a 0-100 loader (files travelling between two devices) and slow, staggered
// entrances. Everything is skipped when the visitor asks for reduced motion. No third-party code.
(function () {
  var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  var root = document.documentElement;
  var loader = document.getElementById("wl-loader");

  // ---- Loader ---------------------------------------------------------------
  function finishLoader() {
    root.classList.remove("wl-loading");
    if (loader) {
      loader.classList.add("done");
      setTimeout(function () { loader.style.display = "none"; }, 900);
    }
    startReveals();
  }

  if (!loader || reduce) {
    finishLoader();
  } else {
    var num = loader.querySelector(".wl-num");
    var bar = loader.querySelector(".wl-bar i");
    var first = !sessionStorage.getItem("wl-seen");
    sessionStorage.setItem("wl-seen", "1");
    var total = first ? 2200 : 1300;   // first visit gets the longer show
    var t0 = null;
    var ease = function (x) { return x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2; };
    var tick = function (ts) {
      if (t0 === null) t0 = ts;
      var p = Math.min(1, (ts - t0) / total);
      var v = Math.round(ease(p) * 100);
      num.textContent = v;
      bar.style.transform = "scaleX(" + (v / 100) + ")";
      if (p < 1) requestAnimationFrame(tick);
      else setTimeout(finishLoader, 250);
    };
    requestAnimationFrame(tick);

    // Page changes: cover the page again before leaving, so the next page's count starts from a clean screen.
    document.addEventListener("click", function (e) {
      var a = e.target.closest && e.target.closest("a[href]");
      if (!a || e.metaKey || e.ctrlKey || e.shiftKey || a.target === "_blank") return;
      var url = new URL(a.href, location.href);
      if (url.origin !== location.origin || (url.pathname === location.pathname && url.hash)) return;
      e.preventDefault();
      loader.style.display = "";
      loader.classList.remove("done");
      loader.classList.add("leaving");
      num.textContent = "0";
      bar.style.transform = "scaleX(0)";
      setTimeout(function () { location.href = url.href; }, 450);
    });
    // Coming back with the Back button can restore a covered page from the cache.
    window.addEventListener("pageshow", function (e) {
      if (e.persisted) { loader.classList.remove("leaving"); finishLoader(); }
    });
  }

  // ---- Staggered entrances ------------------------------------------------
  function startReveals() {
    if (reduce || !("IntersectionObserver" in window)) return;
    var groups = document.querySelectorAll("[data-stagger]");
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (en) {
        if (en.isIntersecting) { en.target.classList.add("in"); io.unobserve(en.target); }
      });
    }, { threshold: 0.12, rootMargin: "0px 0px -6% 0px" });
    groups.forEach(function (g) {
      var step = parseInt(g.getAttribute("data-stagger"), 10) || 160;
      Array.prototype.forEach.call(g.children, function (el, i) {
        el.classList.add("reveal");
        el.style.transitionDelay = (i * step) + "ms";
        // Once it has arrived, drop the delay so hover effects respond at once.
        el.addEventListener("transitionend", function () { el.style.transitionDelay = ""; }, { once: true });
        io.observe(el);
      });
    });
  }
})();
