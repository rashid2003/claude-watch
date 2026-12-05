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
