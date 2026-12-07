/* Buddy on the landing page: the companion that walks along the bottom of the screen showing
   notifications, and its stage in the Buddy section, where the visitor picks the character, previews
   moods and flips the app's on-screen settings. Needs buddy.js and companion-core.js.
   Spec: docs/superpowers/specs/2026-12-05-landing-design-b.md ("Buddy"). */
(function () {
  "use strict";
  var B = window.Buddy, C = window.CompanionCore;
  var stageEl = document.getElementById("stage");
  if (!B || !C || !stageEl) return;

  var BOTTOM = 14;                               // px, matches .cmp { bottom }
  var reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  var wide = window.matchMedia("(min-width: 700px)");
  var HIDE_KEY = "sw-buddy-hidden", CHAR_KEY = "sw-buddy-char", WALK_KEY = "sw-buddy-walks", BUBBLE_KEY = "sw-buddy-bubble";

  function store(k, v) { try { if (v == null) return sessionStorage.getItem(k); sessionStorage.setItem(k, v); } catch (e) { return null; } }

  /* The page's <head> already picked this visit's character (and preloaded its busy sheet). */
  var charName = C.resolveCharacter(store(CHAR_KEY) || document.documentElement.getAttribute("data-buddy-char"), Math.random());
  store(CHAR_KEY, charName);
  document.documentElement.setAttribute("data-buddy-char", charName);
  var name = C.NAMES[charName];

  /* ---------- the stage: the one seat, in the Buddy section ---------- */
  var mySeat = {
    el: stageEl, spot: stageEl.querySelector(".stage-spot"),
    host: stageEl.querySelector(".stage-host"), ghost: stageEl.querySelector(".stage-ghost")
  };
  var picker = document.querySelector("#buddy .pick");
  var prefsEl = document.querySelector("#buddy .bd-prefs");

  /* ---------- the one pet element that moves between the screen and its seat ---------- */
  var pet = document.createElement("button");
  pet.type = "button";
  pet.className = "cmp-pet";
  var petHost = document.createElement("div");
  petHost.className = "cmp-pet-in";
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
    walks: C.prefOn(store(WALK_KEY)), bubbles: C.prefOn(store(BUBBLE_KEY)),
    poseUntil: 0,                // a wave holds its pose until then
    drag: null, suppressClick: false,
    ratio: 0, velocity: 0, jumped: false,
    walk: null                   // "seat" | "home" while walking along the bottom: decide() may turn it round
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
  /* Moving a focused element drops its focus to <body>: give it back, so a keyboard visitor keeps their place. */
  function moveTo(parent) {
    var had = document.activeElement === pet;
    if (pet.parentNode !== parent) parent.insertBefore(pet, parent === layer ? closeBtn : null);
    if (had) pet.focus({ preventScroll: true });
  }
  function face(left) { st.facingLeft = left; B.setFacing(petHost, left); }

  /* ---------- notifications ---------- */
  function canTalk() { return st.mode === "out" && !st.paused && !document.hidden && enabled() && !st.drag && st.bubbles; }

  function scheduleNote(ms) {
    clearTimeout(st.noteTimer);
    if (reduced.matches || !st.bubbles) return;   // reduced motion: bubbles only on click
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
    if (bubble.contains(document.activeElement)) pet.focus({ preventScroll: true });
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
    if (st.mode === "seated" || (st.mode === "out" && !st.bubbles)) { wave(); return; }
    if (st.mode === "out") showNote();
  });

  document.addEventListener("keydown", function (e) { if (e.key === "Escape") hideNote(); });

  function dismiss() {
    st.dismissed = true;
    store(HIDE_KEY, "1");
    hideNote();
    clearTimeout(st.noteTimer);
    stopMotion();
    seatInstant();
    syncPrefs();
  }
  closeBtn.addEventListener("click", function () {
    var hadFocus = document.activeElement === closeBtn;
    dismiss();
    /* × hides with the layer, so a keyboard visitor would drop to <body>: follow Buddy to its stage. */
    if (hadFocus) pet.focus({ preventScroll: true });
  });

  document.addEventListener("visibilitychange", function () {
    if (st.mode !== "out") return;
    if (document.hidden) { hideNote(); setMood("sleeping"); } else setMood("busy");
  });

  /* Quiet while the visitor is deciding: the FAQ and the download section. */
  if ("IntersectionObserver" in window) {
    var quiet = new Set();
    var qio = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) quiet.add(e.target); else quiet.delete(e.target); });
      st.paused = quiet.size > 0;
      if (st.paused) hideNote();
    }, { threshold: 0.3 });
    ["faq", "get"].forEach(function (id) { var el = document.getElementById(id); if (el) qio.observe(el); });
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
  pet.addEventListener("pointercancel", function () { endDrag(); st.suppressClick = false; });   // no click follows a cancel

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
      if (performance.now() < st.poseUntil) {
        /* waving: hold still */
      } else if (st.mood === "busy" && st.walks && !reduced.matches && !document.hidden) {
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

  /* ---------- seat: straight in ---------- */
  function seatInstant() {
    st.mode = "seated";
    st.drag = null;
    layer.classList.remove("on");
    pet.style.transform = "";
    moveTo(mySeat.host);
    mySeat.el.classList.remove("is-away");
    face(false);
    B.setPose(petHost, null);
    setMood(st.seatMood);
  }
  function wave() {
    st.poseUntil = performance.now() + 1200;
    B.setPose(petHost, "wave");
    setTimeout(function () { if (st.mode !== "walking") B.setPose(petHost, null); }, 1200);
  }

  /* ---------- the character: names, the stage caption and the picker ---------- */
  var thumbs = {};
  function labels() {
    pet.setAttribute("aria-label", name + ", the Session Watch buddy. Show a notification");
    closeBtn.setAttribute("aria-label", "Hide " + name + " for this visit");
    mySeat.el.querySelector(".stage-name").textContent = name;
    mySeat.el.querySelector(".stage-desc").textContent = C.BLURBS[charName];
    mySeat.el.querySelector(".stage-away").textContent = name + " is out on your screen ↘";
    mySeat.el.setAttribute("data-char", charName);
    if (picker) Array.prototype.forEach.call(picker.querySelectorAll(".pick-c"), function (b) {
      b.setAttribute("aria-pressed", b.getAttribute("data-char") === charName ? "true" : "false");
    });
  }
  function mountGhost() {
    B.mount(mySeat.ghost, charName, "busy");
    B.setPose(mySeat.ghost, null);
  }

  /* Picking a character swaps the one Buddy: it shrinks away wherever it is (screen, walk or stage)
     and the new one grows into its place. The choice lasts for the visit. */
  var swapGen = 0;
  function pickCharacter(c) {
    if (c === charName || C.CHARACTERS.indexOf(c) < 0) return;
    charName = c; name = C.NAMES[c];
    store(CHAR_KEY, c);
    document.documentElement.setAttribute("data-buddy-char", c);
    labels();
    mountGhost();
    var g = ++swapGen;
    function apply() {
      if (g !== swapGen) return;
      B.mount(petHost, c, st.mood);
      B.setFacing(petHost, st.facingLeft);
      B.setPose(petHost, st.mode === "walking" && st.walk ? "walk" : null);
      petHost.classList.remove("swap-out");
    }
    if (reduced.matches) { apply(); return; }
    petHost.classList.add("swap-out");
    setTimeout(apply, 200);
  }
  if (picker) picker.addEventListener("click", function (e) {
    var b = e.target.closest(".pick-c");
    if (b) pickCharacter(b.getAttribute("data-char"));
  });
  /* The thumbnails play the mood being previewed, as the app's picker does. They load with the section. */
  function mountThumbs() {
    if (!picker || Object.keys(thumbs).length) return;
    Array.prototype.forEach.call(picker.querySelectorAll(".pick-c"), function (b) {
      var c = b.getAttribute("data-char"), host = b.querySelector(".pick-av");
      thumbs[c] = host;
      B.mount(host, c, st.seatMood);
    });
  }
  if (picker) {
    if ("IntersectionObserver" in window) {
      var tio = new IntersectionObserver(function (es) {
        if (es.some(function (e) { return e.isIntersecting; })) { tio.disconnect(); mountThumbs(); }
      }, { rootMargin: "300px" });
      tio.observe(picker);
    } else mountThumbs();
  }

  /* ---------- mood buttons ---------- */
  var moods = document.querySelector("#buddy .moods");
  if (moods) moods.addEventListener("click", function (e) {
    var b = e.target.closest("button[data-mood]");
    if (!b) return;
    st.seatMood = b.getAttribute("data-mood");
    Array.prototype.forEach.call(moods.querySelectorAll("button"), function (x) { x.setAttribute("aria-pressed", x === b ? "true" : "false"); });
    Object.keys(thumbs).forEach(function (n) { B.setMood(thumbs[n], st.seatMood); });
    if (st.mode === "seated") setMood(st.seatMood);
  });

  /* ---------- the app's settings: on the screen, walks around, speech bubble ---------- */
  function prefInput(k) { return prefsEl && prefsEl.querySelector('input[data-pref="' + k + '"]'); }
  function syncPrefs() {
    var on = !st.dismissed, v = { pet: on, walks: st.walks, bubble: st.bubbles };
    Object.keys(v).forEach(function (k) {
      var i = prefInput(k);
      if (!i) return;
      i.checked = v[k];
      if (k !== "pet") { i.disabled = !on; i.closest(".tgl").classList.toggle("off", !on); }   // as in the app
    });
  }
  if (prefsEl) prefsEl.addEventListener("change", function (e) {
    var k = e.target.getAttribute("data-pref"), on = e.target.checked;
    if (k === "pet") {
      if (!on) { dismiss(); return; }
      st.dismissed = false;
      store(HIDE_KEY, "0");
      syncPrefs();
      /* Back on: it steps out as soon as the stage is mostly off screen (now, if it already is). */
      st.ratio = stageRatio();
      if (wide.matches && st.mode === "seated" && st.ratio < 0.15) seatOut();
    } else if (k === "walks") {
      st.walks = on;
      store(WALK_KEY, on ? "1" : "0");
    } else if (k === "bubble") {
      st.bubbles = on;
      store(BUBBLE_KEY, on ? "1" : "0");
      if (on) { if (st.mode === "out") scheduleNote(); } else { hideNote(); clearTimeout(st.noteTimer); }
    }
  });

  /* ---------- start ---------- */
  function start() {
    labels();
    mountGhost();
    syncPrefs();
    requestAnimationFrame(tick);            // always: tick idles while disabled, and widening later needs it
    st.homeX = vw() - petSize() - 40;
    st.ratio = stageRatio();
    /* Disabled, or a load already part-way down with the stage in view: it is simply home. */
    if (!enabled() || st.ratio >= 0.5) { seatInstant(); return; }
    mySeat.el.classList.add("is-away");
    place(st.homeX);
    layer.classList.add("on");
    scheduleNote(5000);
    /* A #fragment smooth-scrolls the page just after load: crossfade, never a walk. */
    if (location.hash) jumpStarted();
    decide();
  }

  /* ---------- seat: arrive and leave ---------- */
  var gen = 0;                       // bumped to cancel whatever walk, hop or crossfade is in flight
  function stopMotion() {
    gen++;
    st.walk = null;
    layer.classList.remove("fade");
    pet.style.transition = ""; pet.style.opacity = "";
  }

  function animate(ms, step, done) {
    var g = gen, t0 = performance.now();
    (function f(now) {
      if (g !== gen) return;
      var p = Math.min(1, Math.max(0, (now - t0) / ms));   // rAF time can be a little before t0
      step(p);
      if (p < 1) requestAnimationFrame(f); else done();
    })(t0);
  }
  function ease(p) { return p < 0.5 ? 2 * p * p : 1 - Math.pow(-2 * p + 2, 2) / 2; }

  /* How much of the stage is in view (what the observer reports, but available synchronously). */
  function stageRatio() {
    var r = stageEl.getBoundingClientRect();
    return r.height ? Math.max(0, Math.min(r.bottom, vh()) - Math.max(r.top, 0)) / r.height : 0;
  }

  /* Where the layer must be, and how much the 96px pet must scale, to fill the stage exactly. */
  function seatTarget() {
    var r = mySeat.spot.getBoundingClientRect(), w = petSize();
    return { x: r.left + r.width / 2 - w / 2, y: r.bottom - (vh() - BOTTOM), scale: r.width / w };
  }

  /* Show the layer at once: the pet is already visible when it steps out of its seat. */
  function showLayerNow() {
    layer.style.transition = "none";
    layer.classList.add("on");
    void layer.offsetWidth;
    layer.style.transition = "";
  }

  function crossfade(fn) {
    var g = gen;
    st.mode = "walking";
    layer.classList.add("fade");
    pet.style.transition = "opacity .2s"; pet.style.opacity = "0";
    setTimeout(function () {
      if (g !== gen) return;
      fn();
      getComputedStyle(pet).opacity;   // the pet just changed parent: settle opacity 0 there so the fade-in runs
      requestAnimationFrame(function () {
        if (g !== gen) return;
        layer.classList.remove("fade");
        pet.style.opacity = "";
        setTimeout(function () { if (g === gen) pet.style.transition = ""; }, 250);
      });
    }, 200);
  }

  function seatIn() {
    seatInstant();
    mySeat.el.classList.add("say");
    B.setPose(petHost, "sit");
    setTimeout(function () { if (st.mode === "seated") wave(); }, 500);
    setTimeout(function () { mySeat.el.classList.remove("say"); }, 1700);
    decide();
  }

  function seatOut() {
    st.mode = "out";
    layer.classList.add("on");             // before the move: a hidden layer can't take the focus back
    moveTo(layer);
    mySeat.el.classList.add("is-away");
    mySeat.el.classList.remove("say");
    st.homeX = C.clamp(st.homeX, minX(), maxX());
    st.offset = 0; st.phase = 0;
    place(st.homeX);
    B.setPose(petHost, null);
    setMood(document.hidden ? "sleeping" : "busy");
    scheduleNote();
    decide();
  }

  function walkHome() {
    st.mode = "walking";
    setMood("busy");
    var x0 = st.x;
    face(st.homeX < x0);
    B.setPose(petHost, "walk");
    st.walk = "home";
    animate(C.walkDuration(st.homeX - x0), function (p) { place(C.lerp(x0, st.homeX, ease(p))); },
      function () { st.walk = null; seatOut(); });
  }

  function arrive() {
    hideNote();
    clearTimeout(st.noteTimer);
    st.drag = null;
    if (quick() || reduced.matches) { crossfade(seatIn); return; }
    st.mode = "walking";
    setMood("busy");
    var from = st.x, tgt = seatTarget();
    face(tgt.x < from);
    B.setPose(petHost, "walk");
    st.walk = "seat";
    animate(C.walkDuration(tgt.x - from), function (p) {
      place(C.lerp(from, seatTarget().x, ease(p)), 0, 1);
    }, function () {
      st.walk = null;
      /* The visitor scrolled on while it walked: don't hop into a seat that is off screen. */
      if (stageRatio() < 0.15) { walkHome(); return; }
      var x0 = st.x;
      animate(520, function (p) {
        var t = seatTarget();          // re-read every frame: the page may scroll mid-hop
        place(C.lerp(x0, t.x, p), C.lerp(0, t.y, ease(p)) - Math.sin(Math.PI * p) * 46, C.lerp(1, t.scale, ease(p)));
      }, seatIn);
    });
  }

  function leave() {
    var r = pet.getBoundingClientRect();
    var offscreen = r.bottom < 0 || r.top > vh();
    if (quick() || reduced.matches || offscreen) { crossfade(seatOut); return; }
    st.mode = "walking";
    var w = petSize(), sx = r.left + r.width / 2 - w / 2, sy = r.bottom - (vh() - BOTTOM), ss = r.width / w;
    place(sx, sy, ss);
    showLayerNow();
    moveTo(layer);
    mySeat.el.classList.add("is-away");
    mySeat.el.classList.remove("say");
    B.setPose(petHost, null);
    animate(480, function (p) {
      place(sx, C.lerp(sy, 0, ease(p)) - Math.sin(Math.PI * p) * 40, C.lerp(ss, 1, ease(p)));
    }, walkHome);
  }

  function decide() {
    if (!enabled()) return;
    /* Mid-walk along the bottom, the visitor scrolled back: turn round from where it is. */
    if (st.walk === "home" && st.ratio >= 0.5) { stopMotion(); arrive(); return; }
    if (st.walk === "seat" && st.ratio < 0.15) { stopMotion(); walkHome(); return; }
    if (st.mode === "walking") return;
    var a = C.seatAction(st.mode, st.ratio);
    if (a === "arrive") arrive(); else if (a === "leave") leave();
  }

  /* Scroll speed and anchor jumps decide walk vs crossfade. A speed only counts while it is fresh;
     a jump (anchor or #fragment, smooth-scrolled by the page CSS) lasts until the scrolling settles. */
  var lastY = window.scrollY, lastT = performance.now(), jumpTimer = 0;
  function jumpStarted() {
    st.jumped = true;
    clearTimeout(jumpTimer);
    jumpTimer = setTimeout(function () { st.jumped = false; }, 1200);   // in case it never scrolls
  }
  window.addEventListener("scroll", function () {
    var now = performance.now();
    /* Cap the interval: after an idle spell one big instant jump (scrollbar, find-in-page) is still fast. */
    st.velocity = Math.abs(window.scrollY - lastY) / Math.min(100, Math.max(1, now - lastT));
    lastY = window.scrollY; lastT = now;
    if (st.jumped) { clearTimeout(jumpTimer); jumpTimer = setTimeout(function () { st.jumped = false; }, 250); }
  }, { passive: true });
  function quick() { return st.jumped || (performance.now() - lastT < 300 && C.isFastScroll(st.velocity)); }
  document.addEventListener("click", function (e) {
    if (e.target.closest && e.target.closest('a[href^="#"]')) jumpStarted();
  });

  if ("IntersectionObserver" in window) {
    new IntersectionObserver(function (es) {
      es.forEach(function (e) { st.ratio = e.intersectionRatio; });
      decide();
    }, { threshold: [0, 0.15, 0.3, 0.5, 0.75, 1] }).observe(stageEl);
  }

  /* Crossing 700px: phones get no companion. */
  wide.addEventListener("change", function () {
    if (!wide.matches) {
      hideNote(); clearTimeout(st.noteTimer);
      if (st.mode !== "seated") { stopMotion(); seatInstant(); }
      return;
    }
    if (st.dismissed) return;
    st.ratio = stageRatio();
    if (st.mode === "seated" && st.ratio < 0.15) seatOut();
  });

  /* Reduced motion switched off mid-visit: automatic bubbles come back. */
  reduced.addEventListener("change", function () { if (st.mode === "out") scheduleNote(); });

  start();
})();
