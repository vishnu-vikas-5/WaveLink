// Theme button: Auto (follows the device), Light or Dark, remembered on this device.
// The choice is applied by the inline line in <head> before the page draws, so there is no flash.
(function () {
  var order = ["auto", "light", "dark"];
  var icons = {
    auto: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M12 3a9 9 0 0 0 0 18z" fill="currentColor"/></svg>',
    light: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>',
    dark: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true"><path d="M21 13A9 9 0 1 1 11 3a7 7 0 0 0 10 10z"/></svg>'
  };
  var names = { auto: "Auto", light: "Light", dark: "Dark" };
  function current() { try { return localStorage.getItem("wl-theme") || "auto"; } catch (e) { return "auto"; } }
  function apply(t) {
    if (t === "auto") delete document.documentElement.dataset.theme; else document.documentElement.dataset.theme = t;
    document.querySelectorAll(".theme-btn").forEach(function (b) {
      b.innerHTML = icons[t] + "<span>" + names[t] + "</span>";
      b.setAttribute("aria-label", "Theme: " + names[t] + ". Change theme");
    });
  }
  document.querySelectorAll(".theme-btn").forEach(function (b) {
    b.addEventListener("click", function () {
      var next = order[(order.indexOf(current()) + 1) % order.length];
      try { if (next === "auto") localStorage.removeItem("wl-theme"); else localStorage.setItem("wl-theme", next); } catch (e) {}
      apply(next);
    });
  });
  apply(current());
})();
