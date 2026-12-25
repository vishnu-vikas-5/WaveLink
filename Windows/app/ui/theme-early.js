// Applies the saved theme before the page draws (no flash). The button is in app.js.
try { var t = localStorage.getItem("wl-theme"); if (t) document.documentElement.dataset.theme = t; } catch (e) {}
