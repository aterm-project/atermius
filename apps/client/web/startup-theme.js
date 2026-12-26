// These colors are available before Flutter paints its first frame. The table
// is checked against AppPalette.resolve by web_startup_palette_test.dart.
(() => {
  const palettes = {
    "dark": {
      "ocean": ["#0c0e11", "#eef2f6", "#b9a6ff", "#ffb55e"],
      "violet": ["#0f0d10", "#f3f0f5", "#df96ec", "#ffb55e"],
      "rose": ["#110d0e", "#f6f0f2", "#ff8dad", "#ffb55e"],
      "amber": ["#0f0e0a", "#f4f1ec", "#e1ae00", "#ffb55e"],
      "graphite": ["#0e0e0f", "#f1f1f4", "#b6b4c1", "#ffb55e"]
    },
    "light": {
      "ocean": ["#f0f2f5", "#181f27", "#49339f", "#9e4b00"],
      "violet": ["#f3f1f4", "#221c25", "#6e178f", "#9e4b00"],
      "rose": ["#f5f1f2", "#261b1f", "#8b004e", "#9e4b00"],
      "amber": ["#f3f2ef", "#231d14", "#644500", "#9e4b00"],
      "graphite": ["#f2f2f3", "#1e1e23", "#4a4a59", "#9e4b00"]
    }
  };

  const root = document.documentElement;
  const meta = document.getElementById('atermius-theme-color');
  const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
  let preference = '';
  try {
    preference = localStorage.getItem('atermius.app-theme.v1') || '';
  } catch (_) {
    // Browser storage can be unavailable in a private or embedded session.
  }
  // What the running app shows along the top edge of the page when that is
  // not the plain background: a wallpaper under its overlay, the terminal
  // overlay, a covering page. Browsers tint their own bar above the page with
  // theme-color, and they read this first tag, not the one Flutter appends.
  // Safari 26 tints its toolbars from the body's background color instead,
  // so the body takes the same color (--app-top-surface in index.html).
  let topSurface = null;

  function apply() {
    const record = preference.length <= 16 ? preference.toLowerCase() : '';
    const colon = record.indexOf(':');
    const mode = (colon < 0 ? record : record.slice(0, colon)).trim();
    // Same default scheme as defaultAppAccent in app_theme.dart.
    const accent = colon < 0 ? 'ocean' : record.slice(colon + 1).trim();
    const light = mode === 'light' || (mode === 'system' && !systemDark.matches);
    const scheme = light ? palettes.light : palettes.dark;
    const [background, text, progress, warning] =
      Object.prototype.hasOwnProperty.call(scheme, accent) ? scheme[accent] : scheme.ocean;
    root.style.colorScheme = light ? 'light' : 'dark';
    root.style.setProperty('--app-background', background);
    root.style.setProperty('--app-text', text);
    root.style.setProperty('--app-progress', progress);
    root.style.setProperty('--app-warning', warning);
    root.style.setProperty('--app-top-surface', topSurface || background);
    meta.content = topSurface || background;
  }

  window.addEventListener('atermius:app-theme', (event) => {
    if (typeof event.detail !== 'string') return;
    preference = event.detail;
    apply();
  });
  // Sent by publishTopSurface in lib/storage/app_theme_store_web.dart; null
  // returns to the theme background.
  window.addEventListener('atermius:top-surface', (event) => {
    const color = event.detail;
    topSurface =
      typeof color === 'string' && /^#[0-9a-f]{6}$/.test(color) ? color : null;
    apply();
  });
  systemDark.addEventListener('change', apply);
  apply();
})();
