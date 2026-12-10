/* Buddy — the Session Watch mascot, exactly as the app draws it. Every frame in assets/buddy/ is
   rendered from the app's own SwiftUI art (Sources/WatchProtocol/BuddyArt.swift) by
   scripts/render-buddy/render.sh; this file only plays those sprite sheets. Three characters, five moods. */
(function () {
  "use strict";

  var MOODS = {
    sleeping:    { accent: "#7399F2", label: "sleeping" },
    busy:        { accent: "#33C79E", label: "busy" },
    needsyou:    { accent: "#FF9E1A", label: "needs you" },
    celebrating: { accent: "#9E66F2", label: "celebrating" },
    error:       { accent: "#ED424D", label: "error" }
  };

  /* One horizontal strip per character × mood: `frames` frames of `size` px, looping every `seconds`.
     Written by scripts/render-buddy/render.sh from assets/buddy/frames.json; don't edit by hand. */
  /* frames:begin */
  var SHEETS = {
    "blobby-sleeping": [60, 4.0000], "blobby-busy": [64, 2.6928], "blobby-needsyou": [75, 3.1416], "blobby-celebrating": [25, 1.0472], "blobby-error": [40, 1.6667],
    "pixel-sleeping": [60, 4.0000], "pixel-busy": [64, 2.6928], "pixel-needsyou": [75, 3.1416], "pixel-celebrating": [25, 1.0472], "pixel-error": [40, 1.6667],
    "bolt-sleeping": [60, 4.0000], "bolt-busy": [64, 2.6928], "bolt-needsyou": [75, 3.1416], "bolt-celebrating": [25, 1.0472], "bolt-error": [40, 1.6667]
  };
  /* frames:end */

  /* The Mac pet walks while its chats work: the busy loop, legs going faster with more chats at
     once (BuddyController.speed, 1…1.8). The companion is always "a few chats". */
  var WALK_RATE = 1.4;

  var script = document.currentScript;
  var DIR = (script && script.src ? script.src.replace(/[^/]*$/, "") : "assets/") + "buddy/";
  var reduced = window.matchMedia ? window.matchMedia("(prefers-reduced-motion: reduce)") : { matches: false };

  /* ---- sheets load once; a player keeps its last frames up until the next sheet is ready ---- */
  var images = {};
  function load(key, then) {
    var im = images[key];
    if (!im) {
      im = images[key] = new Image();
      im.decoding = "async";
      im.src = DIR + key + ".webp";
    }
    if (im.complete && im.naturalWidth) { then(); return; }
    im.addEventListener("load", then, { once: true });
  }

  function sheetFor(p) {
    var m = p.pose === "walk" ? "busy" : p.pose === "wave" ? "celebrating" : p.mood;
    return p.char + "-" + (MOODS[m] ? m : "busy");
  }

  function draw(p) {
    var s = SHEETS[p.shown];
    if (!s) return;
    var n = s[0], i = Math.floor(p.phase * n) % n;
    if (i === p.frame) return;
    p.frame = i;
    p.sprite.style.backgroundPositionX = (n > 1 ? i / (n - 1) * 100 : 0) + "%";
  }

  /* Switch the player to the sheet its mood and pose ask for, from frame 0. */
  function update(p) {
    var want = sheetFor(p);
    kick();                              // a host put back into the page starts moving again
    if (want === p.wanted) return;
    p.wanted = want;
    load(want, function () {
      if (p.wanted !== want) return;
      p.shown = want;
      p.phase = p.phase0; p.frame = -1;
      p.sprite.style.backgroundImage = "url(\"" + DIR + want + ".webp\")";
      p.sprite.style.backgroundSize = SHEETS[want][0] * 100 + "% 100%";
      draw(p);
      p.sprite.classList.add("on");
      kick();
    });
  }

  /* ---- one rAF for every buddy on the page ---- */
  var players = [], running = false, last = 0;
  function kick() {
    if (running || reduced.matches) return;
    running = true; last = 0;
    requestAnimationFrame(tick);
  }
  function tick(now) {
    var dt = last ? Math.min(0.1, (now - last) / 1000) : 0;
    last = now;
    var any = false;
    for (var k = 0; k < players.length; k++) {
      var p = players[k];
      if (p.still || !p.shown || !p.sprite.isConnected) continue;
      any = true;
      var rate = p.pose === "walk" ? WALK_RATE : 1;
      p.phase = (p.phase + dt * rate / SHEETS[p.shown][1]) % 1;
      draw(p);
    }
    if (any && !reduced.matches) requestAnimationFrame(tick); else running = false;
  }
  function onReduced() {
    players.forEach(function (p) { p.phase = p.phase0; draw(p); });
    kick();
  }
  if (reduced.addEventListener) reduced.addEventListener("change", onReduced);

  function player(host) { return host && host._buddy; }

  window.Buddy = {
    MOODS: MOODS,
    SHEETS: SHEETS,
    /* Draws `charName` ("blobby" | "pixel" | "bolt") in `host`, filling it. Returns the element. */
    mount: function (host, charName, mood) {
      var old = player(host);
      if (old) players.splice(players.indexOf(old), 1);
      host.textContent = "";
      var wrap = document.createElement("div");
      wrap.className = "buddy-canvas b-" + charName;
      wrap.setAttribute("role", "img");
      wrap.setAttribute("aria-label", "buddy, the session watch mascot, " + charName);
      var sprite = document.createElement("div");
      sprite.className = "b-sprite";
      wrap.appendChild(sprite);
      host.appendChild(wrap);
      var p = {
        host: host, wrap: wrap, sprite: sprite, char: charName, mood: "busy", pose: null,
        wanted: null, shown: null, frame: -1,
        phase0: Math.min(0.99, Math.max(0, parseFloat(host.getAttribute("data-phase")) || 0)),   // two copies of one sheet don't move in step
        still: !!host.closest(".stage-ghost, [data-buddy-still]")   // silhouettes hold frame 0
      };
      p.phase = p.phase0;
      host._buddy = p;
      players.push(p);
      this.setMood(host, mood || "busy");
      return wrap;
    },
    setMood: function (host, mood) {
      var p = player(host);
      if (!p) return;
      p.mood = mood;
      Object.keys(MOODS).forEach(function (m) { p.wrap.classList.toggle("m-" + m, m === mood); });
      update(p);
    },
    /* Mirror to face left (true) or right (false), as the app's facingLeft does: the whole frame. */
    setFacing: function (host, left) {
      var p = player(host);
      if (p) p.sprite.classList.toggle("is-left", !!left);
    },
    /* "walk" | "sit" | "wave" | null. walk plays the busy loop faster, wave the celebrating loop,
       sit squashes the character as it lands; null goes back to the mood. */
    setPose: function (host, pose) {
      var p = player(host);
      if (!p || p.pose === (pose || null)) return;
      p.pose = pose || null;
      ["walk", "sit", "wave"].forEach(function (x) { p.wrap.classList.toggle("pose-" + x, x === pose); });
      update(p);
    },
    /* The app's eyes drift on their own inside the frames; there is nothing to aim. */
    look: function () {}
  };

  var css = [
    ".buddy-canvas{position:relative;aspect-ratio:1}",
    ".b-sprite{position:absolute;inset:0;background-repeat:no-repeat;background-position:0 0;opacity:0;transition:opacity .35s}",
    ".b-sprite.on{opacity:1}",
    ".b-sprite.is-left{transform:scaleX(-1)}",
    ".b-pixel .b-sprite{image-rendering:pixelated}",
    ".buddy-canvas.pose-sit{transform-origin:50% 100%;animation:bd-sit .5s ease-out both}",
    "@keyframes bd-sit{0%{transform:translateY(-10%)}55%{transform:translateY(2%) scale(1.12,.84)}100%{transform:none}}",
    "@media (prefers-reduced-motion: reduce){.buddy-canvas.pose-sit{animation:none}.b-sprite{transition:none}}"
  ].join("\n");
  var style = document.createElement("style");
  style.textContent = css;
  document.head.appendChild(style);

  /* <span data-buddy="pixel" data-mood="error" data-left data-phase=".5"> draws itself, but only once
     the page has loaded and the element is near the screen: a hidden one (display:none) never loads
     its sheet. data-buddy="current" is the visitor's character (the page's <html data-buddy-char>). */
  function autoMount() {
    var els = Array.prototype.slice.call(document.querySelectorAll("[data-buddy]"));
    function go(el) {
      var c = el.getAttribute("data-buddy");
      if (c === "current") c = document.documentElement.getAttribute("data-buddy-char");
      if (!SHEETS[c + "-busy"]) c = "blobby";
      window.Buddy.mount(el, c, el.getAttribute("data-mood") || "busy");
      if (el.hasAttribute("data-left")) window.Buddy.setFacing(el, true);
    }
    if (!("IntersectionObserver" in window)) { els.forEach(go); return; }
    var io = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) { io.unobserve(e.target); go(e.target); } });
    }, { rootMargin: "200px" });
    els.forEach(function (el) { io.observe(el); });
  }
  if (window.addEventListener) {
    if (document.readyState === "complete") autoMount(); else window.addEventListener("load", autoMount);
  }
})();
