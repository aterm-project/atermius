// Silent-loading splash controller for the Flutter Web entry layer.
//
// Runs synchronously before flutter_bootstrap.js so every later hook can
// reach `window.atermiusSplash`. Responsibilities:
//   1. Present the animated "Starting Atermius…" startup state (vendored
//      GSAP at web/gsap/; CSS breathing fallback when GSAP or motion is out).
//   2. Read the stored-session hint from localStorage as a fast pre-check,
//      then rely on the Dart bridge event 'atermius:auth-resolved'
//      (detail 'anon' | 'workspace' | 'locked') as the authoritative signal.
//   3. Preload the Termius layout static resources in the background
//      (bounded concurrency, timeout) and drive the thin top progress bar.
//   4. Release rules (one continuous animation; the Dart-side session
//      restore and Vault unlock run underneath without a second spinner):
//        - login page ('anon'): splash steps aside immediately; the thin bar
//          stays over the login page until the preload settles.
//        - locked workspace ('locked'): the splash fades once the preload
//          settles so the unlock prompt stays interactive.
//        - console ('workspace'): the splash also waits for the one-shot
//          'atermius:ready' event (AppShell painted its first frame after
//          unlock), with a short grace period so a bundle without that event
//          still hands over instead of holding the console hostage.
//      When no bridge event arrives at all, a first-frame fallback releases
//      the splash; with a stored-session hint the fallback waits briefly so
//      the bridge stays authoritative for the restore phase (guest pages and
//      older bundles still fall back).
//
// No inline event handlers (strict CSP 'self').
(function () {
  "use strict";

  var PRELOAD_RESOURCES = [
    { path: "assets/AssetManifest.bin.json" },
    { path: "assets/FontManifest.json" },
    // Where the build puts each font: pubspec fonts under "assets/assets/…",
    // the framework's icon font under "assets/fonts/…". Probing the other
    // layout as well only logged two 404 errors on every page load.
    { path: "assets/assets/fonts/atermius_icons.ttf", optional: true },
    { path: "assets/fonts/MaterialIcons-Regular.otf", optional: true },
    { path: "sqlite3.wasm" },
    { path: "drift_worker.js" },
    { path: "version.json" },
    { path: "manifest.json", optional: true },
  ];
  var PRELOAD_CONCURRENCY = 4;
  var PRELOAD_TIMEOUT_MS = 30000;
  var FALLBACK_RELEASE_MS = 20000;
  // Hand-over window for the console path: how long to wait for the
  // 'atermius:ready' event after 'atermius:auth-resolved: workspace' before
  // releasing anyway (older Dart bundles never emit it).
  var READY_GRACE_MS = 2000;
  // With a stored-session hint, how long a settled first frame waits for the
  // first bridge event before falling back (guest pages never emit one).
  var BRIDGE_WAIT_MS = 1500;

  var splashEl = document.getElementById("atermius-splash");
  // The splash covers the page before the app's own right-click handling
  // exists; keep the browser menu off it too.
  if (splashEl) {
    splashEl.addEventListener("contextmenu", function (event) {
      event.preventDefault();
    });
  }
  var wordmarkEl = document.getElementById("atermius-wordmark");
  var progressEl = document.getElementById("atermius-progress");
  var fillEl = document.getElementById("atermius-progress-fill");

  var reducedMotion = false;
  try {
    reducedMotion =
      window.matchMedia &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  } catch (_) {
    reducedMotion = false;
  }

  var state = {
    likelyLoggedIn: false,
    authResolved: null, // 'anon' | 'workspace' | 'locked'
    flutterRunning: false,
    firstFrame: false,
    resourcesSettled: false,
    resourcesOk: false,
    ready: false, // 'atermius:ready' (AppShell first frame after unlock)
    readyGraceExpired: false,
    bridgeWaited: false,
    released: false,
    failed: null,
  };

  var resourcesDone = 0;
  var resourcesTotal = 0;
  var failures = [];
  var gsapTimeline = null;
  var readyGraceTimer = null;
  var bridgeWaitTimer = null;

  // --- login pre-check (hint only) -------------------------------------
  // Session snapshots are persisted through flutter_secure_storage (web):
  // localStorage keys look like
  //   secure_storage.atermius.v1.<url-encoded-origin-ns>.session.<user>.<device>
  // Their presence means a session was stored for this browser; the Dart
  // bridge event later corrects the guess (expired sessions land on login).
  function readLoginHint() {
    try {
      var storage = window.localStorage;
      if (!storage) return false;
      for (var i = 0; i < storage.length; i += 1) {
        var key = storage.key(i) || "";
        if (
          key.indexOf("atermius.v1.") !== -1 &&
          key.indexOf(".session.") !== -1
        ) {
          return true;
        }
      }
    } catch (_) {
      // Access errors (private mode, blocked storage) stay "unknown".
    }
    return false;
  }
  state.likelyLoggedIn = readLoginHint();

  // --- animated wordmark ------------------------------------------------
  function splitWordmark() {
    if (!wordmarkEl) return;
    var text = wordmarkEl.textContent || "Starting Atermius…";
    wordmarkEl.textContent = "";
    for (var i = 0; i < text.length; i += 1) {
      var span = document.createElement("span");
      var ch = text.charAt(i);
      if (ch === " ") {
        span.innerHTML = "&nbsp;";
      } else {
        span.textContent = ch;
      }
      wordmarkEl.appendChild(span);
    }
  }

  function startAnimation() {
    if (!wordmarkEl) return;
    if (reducedMotion) return; // static text by design
    var chars = wordmarkEl.querySelectorAll("span");
    if (window.gsap && typeof window.gsap.fromTo === "function") {
      gsapTimeline = window.gsap.fromTo(
        chars,
        { autoAlpha: 0.25, y: 6 },
        {
          autoAlpha: 1,
          y: 0,
          duration: 0.9,
          ease: "sine.inOut",
          stagger: { each: 0.05, from: "start" },
          repeat: -1,
          yoyo: true,
          repeatDelay: 0.35,
        }
      );
    } else {
      // GSAP missing (failed to load): keep a pure-CSS breathing loop.
      wordmarkEl.classList.add("atermius-wordmark-pulse");
    }
  }

  function stopAnimation() {
    if (gsapTimeline) {
      gsapTimeline.kill();
      gsapTimeline = null;
    }
    if (wordmarkEl) wordmarkEl.classList.remove("atermius-wordmark-pulse");
  }

  // --- progress bar -------------------------------------------------------
  function updateProgress() {
    if (!fillEl || resourcesTotal === 0) return;
    var pct = Math.round((resourcesDone / resourcesTotal) * 100);
    fillEl.style.width = Math.max(4, pct) + "%";
  }

  function markResourceDone(entry, ok) {
    resourcesDone += 1;
    if (!ok && entry && !entry.optional) failures.push(entry.path);
    updateProgress();
    if (resourcesDone >= resourcesTotal) settleResources();
  }

  function preloadOne(entry) {
    var url = new URL(entry.path, document.baseURI).href;
    var timeoutId = null;
    var timedOut = false;
    var raced = new Promise(function (resolve, reject) {
      timeoutId = window.setTimeout(function () {
        timedOut = true;
        reject(new Error("preload-timeout"));
      }, PRELOAD_TIMEOUT_MS);
      fetch(url, { cache: "default", credentials: "same-origin" })
        .then(function (response) {
          if (!response.ok) {
            throw new Error("preload-http-" + response.status);
          }
          return response.arrayBuffer();
        })
        .then(function () {
          resolve();
        })
        .catch(reject);
    });
    return raced.then(
      function () {
        if (timeoutId) window.clearTimeout(timeoutId);
        if (timedOut) markResourceDone(entry, false);
        else markResourceDone(entry, true);
      },
      function () {
        if (timeoutId) window.clearTimeout(timeoutId);
        markResourceDone(entry, false);
      }
    );
  }

  // sodium.js is an async script tag: it can finish before the preload
  // starts, and a script element has no "already loaded" flag to read
  // afterwards. Waiting for a load event that had already fired held the
  // splash for the full preload timeout (about 35 s) in front of a signed-in
  // user. Listen from the start instead and remember the outcome.
  var sodiumScript = null;
  var sodiumResult = null; // true | false once known
  var sodiumWaiter = null;
  function noteSodium(ok) {
    if (sodiumResult !== null) return;
    sodiumResult = ok;
    if (sodiumWaiter) sodiumWaiter(ok);
  }
  (function watchSodiumScript() {
    var scripts = document.getElementsByTagName("script");
    for (var i = 0; i < scripts.length; i += 1) {
      var src = scripts[i].getAttribute("src") || "";
      if (src.indexOf("sodium.js") !== -1) {
        sodiumScript = scripts[i];
        break;
      }
    }
    if (!sodiumScript) return;
    if (window.sodium) {
      // It ran before this controller did.
      noteSodium(true);
      return;
    }
    sodiumScript.addEventListener(
      "load",
      function () {
        noteSodium(true);
      },
      { once: true }
    );
    sodiumScript.addEventListener(
      "error",
      function () {
        noteSodium(false);
      },
      { once: true }
    );
  })();

  function trackSodiumScript() {
    // Join the script tag's result instead of fetching a second copy.
    if (!sodiumScript) return;
    resourcesTotal += 1;
    var done = function (ok) {
      markResourceDone({ path: "sodium.js" }, ok);
    };
    if (sodiumResult !== null) done(sodiumResult);
    else sodiumWaiter = done;
  }

  var resourcesResolve = null;
  var resourcesPromise = new Promise(function (resolve) {
    resourcesResolve = resolve;
  });

  function settleResources() {
    if (state.resourcesSettled) return;
    state.resourcesSettled = true;
    state.resourcesOk = failures.length === 0;
    if (progressEl) {
      fillEl && (fillEl.style.width = "100%");
      progressEl.classList.add("is-done");
      if (!state.resourcesOk) progressEl.classList.add("is-failed");
    }
    resourcesResolve({ ok: state.resourcesOk, failures: failures.slice() });
    maybeRelease();
  }

  function startBackgroundPreload() {
    if (state.preloadStarted) return resourcesPromise;
    state.preloadStarted = true;

    var queue = PRELOAD_RESOURCES.slice();
    resourcesTotal = queue.length;
    trackSodiumScript();
    if (progressEl) progressEl.classList.add("is-active");
    updateProgress();

    var active = 0;
    function pump() {
      while (active < PRELOAD_CONCURRENCY && queue.length > 0) {
        var entry = queue.shift();
        active += 1;
        preloadOne(entry).then(function () {
          active -= 1;
          if (
            queue.length === 0 &&
            active === 0 &&
            resourcesDone >= resourcesTotal
          ) {
            settleResources();
          }
          pump();
        });
      }
      if (queue.length === 0 && active === 0 && resourcesDone >= resourcesTotal) {
        settleResources();
      }
    }
    pump();
    window.setTimeout(settleResources, PRELOAD_TIMEOUT_MS + 5000);
    return resourcesPromise;
  }

  // --- release ------------------------------------------------------------
  function releaseSplash() {
    if (state.released) return;
    state.released = true;
    if (readyGraceTimer !== null) {
      window.clearTimeout(readyGraceTimer);
      readyGraceTimer = null;
    }
    if (bridgeWaitTimer !== null) {
      window.clearTimeout(bridgeWaitTimer);
      bridgeWaitTimer = null;
    }
    stopAnimation();
    if (!splashEl) return;
    if (
      window.gsap &&
      !reducedMotion &&
      typeof window.gsap.to === "function"
    ) {
      window.gsap.to(splashEl, {
        autoAlpha: 0,
        y: -10,
        duration: 0.45,
        ease: "power2.out",
        onComplete: function () {
          if (splashEl.parentNode) splashEl.parentNode.removeChild(splashEl);
        },
      });
    } else {
      splashEl.classList.add("atermius-splash-hide");
      window.setTimeout(function () {
        if (splashEl.parentNode) splashEl.parentNode.removeChild(splashEl);
      }, reducedMotion ? 0 : 500);
    }
  }

  function armReadyGrace() {
    // One-shot: repeated or late 'workspace' events must not keep pushing
    // the deadline out.
    if (readyGraceTimer !== null || state.ready || state.readyGraceExpired) {
      return;
    }
    readyGraceTimer = window.setTimeout(function () {
      readyGraceTimer = null;
      state.readyGraceExpired = true;
      maybeRelease();
    }, READY_GRACE_MS);
  }

  function maybeRelease() {
    if (state.released || state.failed) return;
    var resolved = state.authResolved;
    if (resolved === "anon") {
      releaseSplash();
      return;
    }
    if (resolved === "locked") {
      // The unlock prompt is interactive; holding the splash over it would
      // hide the keyboard behind a non-actionable animation.
      if (state.resourcesSettled) releaseSplash();
      return;
    }
    if (resolved === "workspace") {
      // The console hand-over waits for the shell's first painted frame so
      // the fade reveals a live AppShell, not a blank canvas. Slow Vault
      // work or an older bundle without the event releases on the grace.
      if (state.resourcesSettled && (state.ready || state.readyGraceExpired)) {
        releaseSplash();
      }
      return;
    }
    if (resolved === null && state.firstFrame && state.resourcesSettled) {
      // No Dart bridge yet: guest pages / older bundles release on the
      // first frame. A stored-session hint keeps the bridge authoritative
      // for the restore phase (the full-screen restore spinner stays behind
      // the splash) for BRIDGE_WAIT_MS before falling back.
      if (!state.likelyLoggedIn || state.bridgeWaited) {
        releaseSplash();
        return;
      }
      state.bridgeWaited = true;
      if (bridgeWaitTimer === null) {
        bridgeWaitTimer = window.setTimeout(function () {
          bridgeWaitTimer = null;
          maybeRelease();
        }, BRIDGE_WAIT_MS);
      }
    }
  }

  // A failed start is retried by reloading, but only twice per tab: a bundle
  // that stays unreachable (deploy in progress, network down) must not turn
  // into a reload every 1.5 s. After that the page says so and waits.
  var RELOAD_KEY = "atermius.startup-reload.v1";
  var MAX_AUTO_RELOADS = 2;

  function readReloadAttempts() {
    try {
      var value = Number(window.sessionStorage.getItem(RELOAD_KEY) || "0");
      return Number.isInteger(value) && value >= 0 ? value : MAX_AUTO_RELOADS;
    } catch (_) {
      return MAX_AUTO_RELOADS; // no storage to count in: do not loop
    }
  }

  function clearReloadAttempts() {
    try {
      window.sessionStorage.removeItem(RELOAD_KEY);
    } catch (_) {
      // Nothing to clear.
    }
  }

  function showStartFailure() {
    if (!wordmarkEl) return;
    wordmarkEl.textContent =
      "Atermius could not start. Check the connection, then reload the page.";
    var reload = document.createElement("button");
    reload.type = "button";
    reload.textContent = "Reload page";
    reload.style.cssText =
      "display:block;margin:16px auto 0;padding:8px 16px;font:inherit;" +
      "color:inherit;background:transparent;border:1px solid currentColor;" +
      "border-radius:8px;cursor:pointer";
    reload.addEventListener("click", function () {
      clearReloadAttempts();
      window.location.reload();
    });
    wordmarkEl.appendChild(reload);
  }

  function applyFailure(code) {
    if (state.released || state.failed) return;
    state.failed = code || "startup";
    stopAnimation();
    var attempts = readReloadAttempts();
    if (window.navigator.onLine === false || attempts >= MAX_AUTO_RELOADS) {
      showStartFailure();
      return;
    }
    try {
      window.sessionStorage.setItem(RELOAD_KEY, String(attempts + 1));
    } catch (_) {
      showStartFailure();
      return;
    }
    if (wordmarkEl) {
      wordmarkEl.textContent = "Atermius could not start. Reloading…";
    }
    window.setTimeout(function () {
      window.location.reload();
    }, 1500);
  }

  // --- wiring -------------------------------------------------------------
  splitWordmark();
  startAnimation();

  window.addEventListener("atermius:auth-resolved", function (event) {
    var detail = event && event.detail;
    if (detail !== "anon" && detail !== "workspace" && detail !== "locked") {
      return;
    }
    state.authResolved = detail;
    if (detail === "workspace") armReadyGrace();
    maybeRelease();
  });

  // One-shot AppShell-first-frame signal for the console hand-over. It may
  // arrive before or after auth-resolved; maybeRelease reads both states.
  window.addEventListener("atermius:ready", function () {
    state.ready = true;
    maybeRelease();
  });

  window.addEventListener("flutter-first-frame", function () {
    state.firstFrame = true;
    maybeRelease();
  });

  // If the bundle or renderer stalls before Flutter paints, keep a reload
  // action on screen. A late real frame can still take over.
  window.setTimeout(function () {
    if (state.released || state.failed) return;
    if (!state.firstFrame && state.authResolved === null) {
      stopAnimation();
      showStartFailure();
    } else {
      releaseSplash();
    }
  }, FALLBACK_RELEASE_MS);

  window.atermiusSplash = {
    state: state,
    likelyLoggedIn: function () {
      return state.likelyLoggedIn;
    },
    whenResourcesSettled: function () {
      return resourcesPromise;
    },
    startBackgroundPreload: startBackgroundPreload,
    onFlutterRunning: function () {
      state.flutterRunning = true;
      clearReloadAttempts();
    },
    notifyAuthResolved: function (detail) {
      state.authResolved = detail;
      if (detail === "workspace") armReadyGrace();
      maybeRelease();
    },
    notifyReady: function () {
      state.ready = true;
      maybeRelease();
    },
    fail: applyFailure,
  };
})();
