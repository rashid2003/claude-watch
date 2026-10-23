/* Hero terminal — replays the thing the product is for, on a loop:
   several accounts run into their caps, chats die (including ones whose
   window is already closed, and a weekly cap days out), and Session Watch
   resumes all of them by itself as each limit resets. */
(function () {
  "use strict";
  var SPIN = ["·", "✢", "✳", "✶", "✻", "✽"];

  // Each step: html (string), delay before it appears (ms), spin (animate the ✻ in that line).
  var SCRIPT = [
    { h: '<span class="t-faint">$</span> session watch', d: 300 },
    { h: '<span class="t-clay">✻</span> watching 3 accounts', d: 480 },
    { h: '  <span class="dot dot-green"></span> personal <span class="t-faint">·</span> <span class="t-green">free</span> <span class="t-faint">· 12% of 5-hour</span>', d: 200 },
    { h: '  <span class="dot dot-yellow"></span> rashid@work <span class="t-faint">·</span> <span class="t-yellow">working</span> <span class="t-faint">· 91% of 5-hour · cap in ~8 min</span>', d: 200 },
    { h: '  <span class="dot dot-red"></span> team <span class="t-faint">·</span> <span class="t-red">weekly cap</span> <span class="t-faint">· resets in 2 days</span>', d: 300 },
    { h: '&nbsp;', d: 450 },
    { h: '  <span class="t-clay spin">✻</span> <span class="t-dim">rashid@work · migrate the queue schema</span>', d: 600, spin: true },
    { h: '  <span class="t-red">✕ 5-hour limit reached</span> <span class="t-faint">— 2 chats stopped mid-run</span>', d: 1200 },
    { h: '<div class="needs-card"><span class="t-clay">⟳ queued · 4 chats on 2 accounts</span><br><span class="t-dim">migrate the queue schema</span> <span class="t-faint">— window already closed</span><br><span class="t-dim">fix the flaky relay test</span><br><span class="t-faint">+2 on team, waiting out the weekly cap</span></div>', d: 1100 },
    { h: '&nbsp;', d: 600 },
    { h: '<span class="t-clay">✻</span> <span class="t-dim">04:12 · rashid@work reset — resumed 2 chats</span>', d: 1300 },
    { h: '  <span class="t-green">✓</span> <span class="t-dim">verified in the transcript · both replied</span>', d: 800 },
    { h: '<span class="t-clay">✻</span> <span class="t-dim">sun 09:00 · team weekly cap reset — resumed 2 chats</span>', d: 1200 },
    { h: '  <span class="t-green">✓</span> <span class="t-dim">verified in the transcript · both replied</span>', d: 800 },
    { h: '<span class="t-green">✓ all 4 back at work</span> <span class="t-faint">— nothing woke you up</span>', d: 600 }
  ];

  function run(body) {
    var i = 0, spinTimer = null;
    body.textContent = "";
    var reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

    function spinLine(lineEl) {
      var s = 0;
      var g = lineEl.querySelector(".spin");
      if (!g || reduced) return null;
      return setInterval(function () { s = (s + 1) % SPIN.length; g.textContent = SPIN[s]; }, 120);
    }

    function next() {
      if (i >= SCRIPT.length) {
        if (spinTimer) { clearInterval(spinTimer); spinTimer = null; }
        setTimeout(function () { run(body); }, 5000);
        return;
      }
      var step = SCRIPT[i++];
      setTimeout(function () {
        if (spinTimer) { clearInterval(spinTimer); spinTimer = null; }
        var line = document.createElement("div");
        line.className = "tl";
        line.innerHTML = step.h;
        body.appendChild(line);
        if (step.spin) spinTimer = spinLine(line);
        next();
      }, reduced ? 60 : step.d);
    }
    next();
  }

  document.addEventListener("DOMContentLoaded", function () {
    var body = document.getElementById("term-demo");
    if (!body) return;
    if ("IntersectionObserver" in window) {
      var started = false;
      new IntersectionObserver(function (entries, obs) {
        if (!started && entries[0].isIntersecting) { started = true; run(body); obs.disconnect(); }
      }, { threshold: 0.2 }).observe(body);
      // fallback: start anyway after 1.5s so the hero is never blank
      setTimeout(function () { if (!started) { started = true; run(body); } }, 1500);
    } else {
      run(body);
    }
  });
})();
