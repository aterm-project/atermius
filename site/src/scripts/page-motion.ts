import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import '../styles/palette.css';
import { storyScrollStops } from './story-motion';

const paletteTokens = ['--tone', '--tone-next', '--tone-third', '--wash'] as const;
const animatedTokens = ['--live-tone', '--live-next', '--live-third', '--live-wash'] as const;
const paletteSelector = '[data-palette-stop]';
const colorScopes = '[data-palette-stop]:not([data-story-chapter]), .header, .tour-index, .footer, .lightbox';
const blendEase = gsap.parseEase('sine.inOut');

type ColorSet = [string, string, string, string];
type Stop = { top: number; colors: ColorSet };

function preparePalette(page: HTMLElement) {
  const ambient = document.createElement('div');
  ambient.className = 'palette-ambient';
  ambient.setAttribute('aria-hidden', 'true');
  const field = document.createElement('div');
  field.className = 'palette-field';
  const near = document.createElement('div');
  const far = document.createElement('div');
  near.className = far.className = 'palette-light';
  field.append(near, far);
  ambient.append(field);
  page.prepend(ambient);
  page.dataset.paletteLive = '';

  const nearOpacity = gsap.quickSetter(near, 'opacity');
  const farOpacity = gsap.quickSetter(far, 'opacity');
  const drift = gsap.quickSetter(field, 'yPercent');
  const chroma = new Map<string, ColorSet>();
  const markers = [...page.querySelectorAll<HTMLElement>(paletteSelector)].map((marker) => {
    const tone = marker.getAttribute('data-palette-stop') || page.dataset.tone || 'overview';
    let colors = chroma.get(tone);
    if (!colors) {
      far.dataset.tone = tone;
      const computed = getComputedStyle(far);
      colors = paletteTokens.map((token) => computed.getPropertyValue(token).trim()) as ColorSet;
      chroma.set(tone, colors);
    }
    return { marker, colors };
  });
  delete far.dataset.tone;

  const visible = new Set<HTMLElement>();
  const tinted = new Set<HTMLElement>();
  let liveColors: ColorSet | undefined;

  function tint(scope: HTMLElement, colors: ColorSet) {
    colors.forEach((color, index) => {
      const token = animatedTokens[index];
      if (scope.style.getPropertyValue(token) !== color) scope.style.setProperty(token, color);
    });
    if (scope !== page && !tinted.has(scope)) {
      scope.dataset.paletteTinted = '';
      tinted.add(scope);
    }
  }

  const observer = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      const scope = target as HTMLElement;
      if (isIntersecting) {
        visible.add(scope);
        if (liveColors) tint(scope, liveColors);
      } else {
        visible.delete(scope);
      }
    }
  }, { rootMargin: '160px 0px' });
  for (const scope of page.querySelectorAll<HTMLElement>(colorScopes)) observer.observe(scope);

  let stops: Stop[] = [];
  let pair = -1;
  let previousShade = -1;
  let mixColors: (amount: number) => ColorSet;

  function measure(scroll: number) {
    const story = storyScrollStops(page);
    const focusLine = window.innerHeight * 0.52;
    stops = markers.map(({ marker, colors }) => ({
      top: Math.max(0, story?.get(marker) ?? (marker.getBoundingClientRect().top + scroll - focusLine)),
      colors,
    })).sort((a, b) => a.top - b.top);
    pair = previousShade = -1;
  }

  function render(scroll: number, progress: number) {
    if (!stops.length) return;
    const next = stops.findIndex((stop) => stop.top > scroll);
    const index = next === -1 ? stops.length - 1 : Math.max(0, next - 1);
    const from = stops[index];
    const to = stops[index + 1] ?? from;
    if (index !== pair) {
      paletteTokens.forEach((token, color) => {
        near.style.setProperty(token, from.colors[color]);
        far.style.setProperty(token, to.colors[color]);
      });
      mixColors = gsap.utils.interpolate(from.colors, to.colors);
      pair = index;
      previousShade = -1;
    }

    const span = to.top - from.top;
    const amount = span > 0 ? blendEase(gsap.utils.clamp(0, 1, (scroll - from.top) / span)) : 0;
    nearOpacity(1 - amount);
    farOpacity(amount);
    drift(12 - progress * 24);

    // Composite the lighting every frame and limit accent repaints to visible regions.
    const shade = Math.round(amount * 24);
    if (shade !== previousShade) {
      liveColors = mixColors(shade / 24);
      tint(page, liveColors);
      for (const scope of visible) tint(scope, liveColors);
      previousShade = shade;
    }
  }

  return {
    measure,
    render,
    dispose() {
      observer.disconnect();
      liveColors = undefined;
      for (const scope of tinted) {
        delete scope.dataset.paletteTinted;
        animatedTokens.forEach((token) => scope.style.removeProperty(token));
      }
      ambient.remove();
      delete page.dataset.paletteLive;
      animatedTokens.forEach((token) => page.style.removeProperty(token));
    },
  };
}

export function mountPageMotion(page: HTMLElement, animated: boolean) {
  const canAnimatePalette = animated && page.hasAttribute('data-palette-page') && Boolean(page.querySelector(paletteSelector));
  const palette = canAnimatePalette ? preparePalette(page) : undefined;
  const progressBar = animated ? page.querySelector<HTMLElement>('[data-reading-progress]') : null;
  const index = [...page.querySelectorAll<HTMLAnchorElement>('.tour-index a, .reader aside nav a[href^="#"]')]
    .flatMap((link) => {
      const section = page.querySelector<HTMLElement>(link.hash);
      return section ? [{ link, section, top: 0 }] : [];
    });
  if (!palette && !progressBar && !index.length) return;

  let current = -1;
  if (progressBar) gsap.set(progressBar, { scaleX: 0 });
  const setProgress = progressBar && gsap.quickSetter(progressBar, 'scaleX');

  function update(self: ScrollTrigger) {
    const scroll = self.scroll();
    if (setProgress) setProgress(self.progress);
    palette?.render(scroll, self.progress);
    if (!index.length) return;
    const next = index.findIndex(({ top }) => top > scroll + 160);
    const selected = next === -1 ? index.length - 1 : Math.max(0, next - 1);
    if (selected === current) return;
    index[current]?.link.removeAttribute('aria-current');
    index[selected].link.setAttribute('aria-current', 'location');
    current = selected;
  }

  ScrollTrigger.create({
    start: 0,
    end: 'max',
    refreshPriority: -1,
    onUpdate: update,
    onRefresh(self) {
      const scroll = self.scroll();
      for (const point of index) point.top = point.section.getBoundingClientRect().top + scroll;
      palette?.measure(scroll);
      update(self);
    },
  });

  return () => {
    palette?.dispose();
    index[current]?.link.removeAttribute('aria-current');
  };
}
