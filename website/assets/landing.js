/* Landing page chrome: nav background on scroll, and the reveal-on-scroll.
   Hero content is revealed straight away so it never depends on the observer. */
(function () {
  "use strict";
  var nav = document.getElementById("nav");
  function onScroll() { if (nav) nav.classList.toggle("scrolled", window.scrollY > 8); }
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  var els = Array.prototype.slice.call(document.querySelectorAll(".reveal"));
  var hero = els.filter(function (el) { return el.closest(".hero"); });
  requestAnimationFrame(function () { hero.forEach(function (el) { el.classList.add("in"); }); });

  var rest = els.filter(function (el) { return hero.indexOf(el) < 0; });
  if (!("IntersectionObserver" in window)) { rest.forEach(function (el) { el.classList.add("in"); }); return; }
  var io = new IntersectionObserver(function (entries) {
    entries.forEach(function (e) {
      if (e.isIntersecting) { e.target.classList.add("in"); io.unobserve(e.target); }
    });
  }, { rootMargin: "0px 0px -8% 0px", threshold: 0.12 });
  rest.forEach(function (el) { io.observe(el); });
})();

/* The hero's reset card: Acme's clock ticks to 4:00:00, the cap resets and its three chats flip to
   resumed one by one, then it holds and plays again. The markup is the final state, which is what
   reduced motion (and no JS) shows. */
(function () {
  "use strict";
  var card = document.getElementById("reset-card");
  if (!card || !window.matchMedia || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  var time = card.querySelector(".rc-time");
  var rows = Array.prototype.slice.call(card.querySelectorAll(".rc-rows li"));
  var timer = null;
  function at(ms, f) { timer = setTimeout(f, ms); }
  function play() {
    card.classList.remove("is-reset", "is-back");
    rows.forEach(function (r) { r.classList.remove("done"); });
    var s = 55;
    (function tick() {
      time.textContent = s < 60 ? "3:59:" + s : "4:00:00";
      if (s < 60) { s++; at(1000, tick); return; }
      card.classList.add("is-reset");
      var i = 0;
      (function flip() {
        if (i < rows.length) { rows[i++].classList.add("done"); at(650, flip); return; }
        card.classList.add("is-back");
        at(7000, play);
      })();
    })();
  }
  /* Only while it can be seen: stop when scrolled away or the tab is hidden, restart from the top. */
  var seen = true;
  function sync() {
    var run = seen && !document.hidden;
    if (run && !timer) at(900, play);
    if (!run && timer) {
      clearTimeout(timer); timer = null;
      card.classList.add("is-reset", "is-back");
      rows.forEach(function (r) { r.classList.add("done"); });
      time.textContent = "4:00:00";
    }
  }
  document.addEventListener("visibilitychange", sync);
  if ("IntersectionObserver" in window) {
    new IntersectionObserver(function (es) { seen = es[es.length - 1].isIntersecting; sync(); }).observe(card);
  } else sync();
})();
