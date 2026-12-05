/* Buddy on the landing page: the companion that walks along the bottom of the screen showing
   notifications, and its seat in the Buddy section. Needs buddy.js and companion-core.js.
   Spec: docs/superpowers/specs/2026-12-05-landing-design-b.md ("Buddy"). */
(function () {
  "use strict";
  var B = window.Buddy, C = window.CompanionCore;
  var seatsEl = document.getElementById("seats");
  if (!B || !C || !seatsEl) return;

  var BOTTOM = 14;                               // px, matches .cmp { bottom }
  var reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  var wide = window.matchMedia("(min-width: 700px)");
  var HIDE_KEY = "sw-buddy-hidden", CHAR_KEY = "sw-buddy-char";

  function store(k, v) { try { if (v == null) return sessionStorage.getItem(k); sessionStorage.setItem(k, v); } catch (e) { return null; } }

  var charName = store(CHAR_KEY);
  if (C.CHARACTERS.indexOf(charName) < 0) { charName = C.pickCharacter(Math.random()); store(CHAR_KEY, charName); }
  var name = C.NAMES[charName];

  /* ---------- seats ---------- */
  var seats = {};
  Array.prototype.forEach.call(seatsEl.querySelectorAll(".seat"), function (s) {
    var n = s.getAttribute("data-char");
    seats[n] = { el: s, spot: s.querySelector(".seat-spot"), host: s.querySelector(".seat-host"), ghost: s.querySelector(".seat-ghost") };
    if (n !== charName) B.mount(seats[n].host, n, "busy");
  });
  var mySeat = seats[charName];
  if (!mySeat) return;
  B.mount(mySeat.ghost, charName, "busy");
  B.setPose(mySeat.ghost, null);
  mySeat.el.querySelector(".seat-away").textContent = name + " is out on your screen ↘";

  /* ---------- the one pet element that moves between the screen and its seat ---------- */
  var pet = document.createElement("button");
  pet.type = "button";
  pet.className = "cmp-pet";
  pet.setAttribute("aria-label", name + ", the Session Watch buddy. Show a notification");
  var petHost = document.createElement("div");
  petHost.style.cssText = "width:100%;height:100%";
  pet.appendChild(petHost);
  B.mount(petHost, charName, "busy");

  var layer = document.createElement("div");
  layer.className = "cmp";
  var bubble = document.createElement("div");
  bubble.className = "cmp-bubble";
  bubble.setAttribute("role", "status");
  bubble.setAttribute("aria-live", "polite");
  var closeBtn = document.createElement("button");
  closeBtn.type = "button";
  closeBtn.className = "cmp-x";
  closeBtn.setAttribute("aria-label", "Hide " + name + " for this visit");
  closeBtn.textContent = "×";
  layer.appendChild(bubble);
  layer.appendChild(pet);
  layer.appendChild(closeBtn);
  document.body.appendChild(layer);

  var st = {
    mode: "out",                 // out | walking | seated
    x: 0, homeX: 0, offset: 0, phase: 0,
    facingLeft: false,
    mood: "busy", seatMood: "busy",
    noteIdx: -1, noteTimer: 0, bubbleTimer: 0,
    paused: false,
    dismissed: store(HIDE_KEY) === "1",
    drag: null, suppressClick: false,
    ratio: 0, velocity: 0, jumped: false
  };

  function enabled() { return wide.matches && !st.dismissed; }
  function petSize() { return 96; }
  function minX() { return 8; }
  /* The viewport without scrollbars: what position:fixed is laid out against. */
  function vw() { return document.documentElement.clientWidth || window.innerWidth; }
  function vh() { return document.documentElement.clientHeight || window.innerHeight; }
  function maxX() { return vw() - petSize() - 8; }
  function place(x, y, scale) {
    st.x = x;
    layer.style.transform = "translate3d(" + x.toFixed(1) + "px," + (y || 0).toFixed(1) + "px,0)";
    pet.style.transform = scale && scale !== 1 ? "scale(" + scale.toFixed(3) + ")" : "";
  }
  function setMood(m) { st.mood = m; B.setMood(petHost, m); }
  function face(left) { st.facingLeft = left; B.setFacing(petHost, left); }

  /* ---------- notifications ---------- */
  function canTalk() { return st.mode === "out" && !st.paused && !document.hidden && enabled() && !st.drag; }

  function scheduleNote(ms) {
    clearTimeout(st.noteTimer);
    if (reduced.matches) return;          // reduced motion: bubbles only on click
    st.noteTimer = setTimeout(function () {
      if (canTalk()) showNote(); else scheduleNote(4000);
    }, ms == null ? C.nextDelay(Math.random()) : ms);
  }

  function showNote() {
    st.noteIdx = C.nextNote(st.noteIdx, Math.random());
    var n = C.NOTES[st.noteIdx];
    setMood(n.mood);
    bubble.textContent = "";
    var b = document.createElement("button");
    b.type = "button";
    b.className = "cmp-note";
    b.setAttribute("data-target", n.target);
    var dot = document.createElement("i"); dot.setAttribute("aria-hidden", "true");
    var txt = document.createElement("div");
    var t = document.createElement("b"); t.textContent = n.title;
    var r = document.createElement("span"); r.textContent = n.reason;
    txt.appendChild(t); txt.appendChild(r);
    b.appendChild(dot); b.appendChild(txt);
    bubble.appendChild(b);
    bubble.className = "cmp-bubble show m-" + n.mood + (st.x > vw() / 2 ? " to-left" : "");
    clearTimeout(st.bubbleTimer);
    st.bubbleTimer = setTimeout(hideNote, 6000);
    scheduleNote();
  }

  function hideNote() {
    clearTimeout(st.bubbleTimer);
    bubble.classList.remove("show");
    if (st.mode === "out") setMood(document.hidden ? "sleeping" : "busy");
  }

  bubble.addEventListener("click", function (e) {
    var b = e.target.closest(".cmp-note");
    if (!b) return;
    var el = document.querySelector(b.getAttribute("data-target"));
    hideNote();
    setMood("celebrating");
    setTimeout(function () { if (st.mode === "out") setMood("busy"); }, 1500);
    if (el) el.scrollIntoView({ behavior: reduced.matches ? "auto" : "smooth", block: "center" });
  });

  pet.addEventListener("click", function () {
    if (st.suppressClick) { st.suppressClick = false; return; }
    if (st.mode === "seated") { wave(); return; }
    if (st.mode === "out") showNote();
  });

  document.addEventListener("keydown", function (e) { if (e.key === "Escape") hideNote(); });

  closeBtn.addEventListener("click", function () {
    st.dismissed = true;
    store(HIDE_KEY, "1");
    hideNote();
    clearTimeout(st.noteTimer);
    seatInstant();
  });

  document.addEventListener("visibilitychange", function () {
    if (st.mode !== "out") return;
    if (document.hidden) { hideNote(); setMood("sleeping"); } else setMood("busy");
  });

  /* Quiet while the visitor is deciding: pricing and FAQ. */
  if ("IntersectionObserver" in window) {
    var quiet = new Set();
    var qio = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) quiet.add(e.target); else quiet.delete(e.target); });
      st.paused = quiet.size > 0;
      if (st.paused) hideNote();
    }, { threshold: 0.3 });
    ["pricing", "faq"].forEach(function (id) { var el = document.getElementById(id); if (el) qio.observe(el); });
  }

  /* ---------- drag along the bottom ---------- */
  pet.addEventListener("pointerdown", function (e) {
    st.suppressClick = false;               // a drag that never produced a click must not eat the next one
    if (st.mode !== "out" || e.button !== 0) return;
    st.drag = { x0: e.clientX, from: st.x, moved: false };
    pet.setPointerCapture(e.pointerId);
  });
  pet.addEventListener("pointermove", function (e) {
    if (!st.drag) return;
    var dx = e.clientX - st.drag.x0;
    if (Math.abs(dx) > 4) { st.drag.moved = true; hideNote(); }
    if (st.drag.moved) { face(dx < 0); place(C.clamp(st.drag.from + dx, minX(), maxX())); }
  });
  function endDrag() {
    if (!st.drag) return;
    if (st.drag.moved) { st.homeX = st.x; st.offset = 0; st.phase = 0; st.suppressClick = true; }
    st.drag = null;
  }
  pet.addEventListener("pointerup", endDrag);
  pet.addEventListener("pointercancel", endDrag);

  /* ---------- eyes follow the cursor ---------- */
  window.addEventListener("pointermove", function (e) {
    if (st.mode === "walking") return;
    var r = pet.getBoundingClientRect();
    var x = (e.clientX - (r.left + r.width / 2)) / 300, y = (e.clientY - (r.top + r.height / 3)) / 300;
    B.look(petHost, st.facingLeft ? -x : x, y);
  }, { passive: true });

  /* ---------- wander loop ---------- */
  var last = 0;
  function tick(t) {
    var dt = last ? Math.min(50, t - last) : 16;
    last = t;
    if (st.mode === "out" && !st.drag && enabled()) {
      var lo = minX(), hi = maxX();
      st.homeX = C.clamp(st.homeX, lo, hi);
      if (st.mood === "busy" && !reduced.matches && !document.hidden) {
        st.phase += (dt / 1000) * 0.7;
        var w = C.wander(st.phase, C.reachFor(st.homeX, lo, hi));
        st.offset += (w.offset - st.offset) * (1 - Math.pow(0.75, dt / 33));
        face(w.facingLeft);
        B.setPose(petHost, "walk");
      } else {
        st.offset *= 0.9;
        if (Math.abs(st.offset) < 0.3) st.offset = 0;
        B.setPose(petHost, null);
      }
      place(C.clamp(st.homeX + st.offset, lo, hi));
    }
    requestAnimationFrame(tick);
  }

  /* ---------- seat: filled in by Task 8 ---------- */
  function seatInstant() {
    st.mode = "seated";
    layer.classList.remove("on");
    pet.style.transform = "";
    mySeat.host.appendChild(pet);
    mySeat.el.classList.remove("is-away");
    face(false);
    B.setPose(petHost, null);
    setMood(st.seatMood);
  }
  function wave() {
    B.setPose(petHost, "wave");
    setTimeout(function () { if (st.mode === "seated") B.setPose(petHost, null); }, 1200);
  }

  /* ---------- mood buttons ---------- */
  var moods = document.querySelector("#buddy .moods");
  if (moods) moods.addEventListener("click", function (e) {
    var b = e.target.closest("button[data-mood]");
    if (!b) return;
    st.seatMood = b.getAttribute("data-mood");
    Array.prototype.forEach.call(moods.querySelectorAll("button"), function (x) { x.setAttribute("aria-pressed", x === b ? "true" : "false"); });
    Object.keys(seats).forEach(function (n) { if (n !== charName) B.setMood(seats[n].host, st.seatMood); });
    if (st.mode === "seated") setMood(st.seatMood);
  });

  /* ---------- start ---------- */
  function start() {
    requestAnimationFrame(tick);            // always: tick idles while disabled, and widening later needs it
    st.homeX = vw() - petSize() - 40;
    if (!enabled()) { seatInstant(); return; }
    mySeat.el.classList.add("is-away");
    place(st.homeX);
    layer.classList.add("on");
    scheduleNote(5000);
  }
  start();

  /* Exposed for Task 8 (same file) */
  window.__swCompanion = { st: st, layer: layer, pet: pet, petHost: petHost, mySeat: mySeat, place: place,
    setMood: setMood, face: face, hideNote: hideNote, scheduleNote: scheduleNote, seatInstant: seatInstant,
    wave: wave, enabled: enabled, petSize: petSize, BOTTOM: BOTTOM, reduced: reduced, wide: wide };
})();
