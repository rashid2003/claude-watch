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

/* The hero's prompt card: the prompt waits, Allow is tapped, it reads "Allowed from iPhone", then it
   holds and plays again. The markup is the waiting prompt, which is what reduced motion (and no JS) shows. */
(function () {
  "use strict";
  var card = document.getElementById("prompt-card");
  if (!card || !window.matchMedia || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  var timer = null;
  function at(ms, f) { timer = setTimeout(f, ms); }
  function play() {
    card.classList.remove("is-tap", "is-allowed");
    at(2600, function () {
      card.classList.add("is-tap");
      at(450, function () {
        card.classList.add("is-allowed");
        at(4200, play);
      });
    });
  }
  /* Only while it can be seen: stop when scrolled away or the tab is hidden, restart from the top. */
  var seen = true;
  function sync() {
    var run = seen && !document.hidden;
    if (run && !timer) play();
    if (!run && timer) { clearTimeout(timer); timer = null; card.classList.remove("is-tap", "is-allowed"); }
  }
  document.addEventListener("visibilitychange", sync);
  if ("IntersectionObserver" in window) {
    new IntersectionObserver(function (es) { seen = es[es.length - 1].isIntersecting; sync(); }).observe(card);
  } else sync();
})();
