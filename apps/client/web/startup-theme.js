// These colors are available before Flutter paints its first frame. The table
// is checked against AppPalette.resolve by web_startup_palette_test.dart.
(() => {
  const palettes = {
    "dark": {
      "ocean": ["#0c0e11", "#eef2f6", "#90c2ff", "#ffb55e"],
      "violet": ["#0e0d11", "#f2f1f6", "#caadff", "#ffb55e"],
      "rose": ["#110d0e", "#f6f0f1", "#ff9cbb", "#ffb55e"],
      "amber": ["#100d0b", "#f4f1ed", "#f2b144", "#ffb55e"],
      "graphite": ["#0d0e0f", "#f0f2f4", "#b8bfc8", "#ffb55e"]
    },
    "light": {
      "ocean": ["#f0f2f5", "#181f27", "#2c5e94", "#9e4b00"],
      "violet": ["#f2f1f5", "#1f1d26", "#66489a", "#9e4b00"],
      "rose": ["#f5f1f2", "#261b1e", "#982f5b", "#9e4b00"],
      "amber": ["#f4f1ef", "#241d15", "#7c5200", "#9e4b00"],
      "graphite": ["#f1f2f3", "#1b1f23", "#565d65", "#9e4b00"]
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
