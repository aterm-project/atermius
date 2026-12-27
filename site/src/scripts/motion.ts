import { mountPicker } from './picker';
import '@fontsource-variable/inter/wght.css';
import '@fontsource-variable/jetbrains-mono/wght.css';
import '../styles/global.css';
import '../styles/guide.css';
import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import Swup from 'swup';
import SwupHeadPlugin from '@swup/head-plugin';
import SwupA11yPlugin from '@swup/a11y-plugin';
import { mountMcpDemo } from './mcp-motion';
import { mountPageMotion } from './page-motion';
import { mountStory } from './story-motion';

gsap.registerPlugin(ScrollTrigger);

const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const swup = new Swup({
  containers: ['#swup'],
  animationSelector: '.transition-page',
  plugins: [
    new SwupHeadPlugin(),
    new SwupA11yPlugin({
      announcements: {
        en: { visit: 'Navigated to {title}', url: 'New page at {url}' },
        'zh-CN': { visit: '已打开 {title}', url: '已打开 {url}' },
      },
    }),
  ],
});
let disposePage = mountPage(true);

swup.hooks.before('content:replace', () => disposePage());
swup.hooks.on('page:view', () => {
  disposePage = mountPage(false);
});
swup.hooks.before('scroll:anchor', (visit, { hash, options }) => {
  if (visit.from.url === visit.to.url && !visit.history.popstate && hash !== '#main' && !reducedMotion.matches) {
    options.behavior = 'smooth';
  }
});

function mountPage(initial: boolean) {
  const page = document.querySelector<HTMLElement>('#swup')!;
  document.documentElement.lang = page.lang;
  const controller = new AbortController();
  const { signal } = controller;
  mountPicker(page, signal);
  const lightbox = page.querySelector<HTMLDialogElement>('[data-lightbox]')!;
  const lightboxImage = lightbox.querySelector<HTMLImageElement>('[data-lightbox-image]')!;
  const shotStatus = lightbox.querySelector<HTMLElement>('[data-shot-status]')!;
  const original = lightbox.querySelector<HTMLAnchorElement>('[data-original]')!;
  const menus = [...page.querySelectorAll<HTMLDetailsElement>('[data-page-menu]')];
  let lastShot: HTMLAnchorElement | null = null;
  let fullSize: HTMLImageElement | undefined;
  let loadingTimer = 0;

  const clearImageFeedback = () => {
    window.clearTimeout(loadingTimer);
    fullSize = undefined;
    shotStatus.textContent = '';
    shotStatus.hidden = true;
  };

  page.addEventListener('click', (event) => {
    const target = event.target as Element;
    const link = target.closest<HTMLAnchorElement>('a[data-shot]');
    menus.forEach((menu) => {
      if (menu.open && (target.closest('a') || !menu.contains(target))) menu.open = false;
    });
    if (!link || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    if (typeof lightbox.showModal !== 'function') return;
    event.preventDefault();
    lastShot = link;
    clearImageFeedback();
    const preview = link.querySelector('img')!;
    const ratio = Number(preview.getAttribute('width')) / Number(preview.getAttribute('height'));
    lightbox.style.setProperty('--image-ratio', String(ratio));
    lightboxImage.src = preview.currentSrc || preview.src;
    lightboxImage.alt = preview.alt;
    original.href = link.href;
    lightbox.showModal();

    if (lightboxImage.src === link.href) return;
    const image = fullSize = new Image();
    loadingTimer = window.setTimeout(() => {
      shotStatus.hidden = false;
      shotStatus.textContent = shotStatus.dataset.loading ?? '';
    }, 220);
    image.onload = () => {
      if (fullSize !== image) return;
      lightboxImage.src = image.src;
      clearImageFeedback();
    };
    image.onerror = () => {
      if (fullSize !== image) return;
      clearImageFeedback();
      shotStatus.hidden = false;
      shotStatus.textContent = shotStatus.dataset.error ?? '';
    };
    image.src = link.href;
  }, { signal });

  lightbox.addEventListener('click', (event) => {
    if (event.target === lightbox || (event.target as Element).closest('[data-close]')) lightbox.close();
  }, { signal });

  lightbox.addEventListener('close', () => {
    clearImageFeedback();
    lightboxImage.removeAttribute('src');
    lastShot?.focus({ preventScroll: true });
  }, { signal });

  page.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || lightbox.open) return;
    const menu = menus.find((item) => item.open);
    if (!menu) return;
    menu.open = false;
    menu.querySelector('summary')?.focus();
  }, { signal });

  const animation = mountScrollMotion(page, initial);

  return () => {
    controller.abort();
    clearImageFeedback();
    animation.revert();
    if (lightbox.open) lightbox.close();
  };
}

function mountScrollMotion(page: HTMLElement, initial: boolean) {
  const animation = gsap.matchMedia(page);
  animation.add({
    always: 'all',
    motion: '(prefers-reduced-motion: no-preference)',
    forced: '(forced-colors: active)',
  }, (context) => {
    const { motion, forced } = context.conditions!;
    return mountMcpDemo(page, motion && !forced);
  });
  animation.add({ pinned: '(prefers-reduced-motion: no-preference) and (min-width: 961px) and (min-height: 620px)', forced: '(forced-colors: active)' }, (context) => {
    if (context.conditions?.pinned && !context.conditions.forced) return mountStory(page);
  });
  animation.add({ always: 'all', motion: '(prefers-reduced-motion: no-preference)', forced: '(forced-colors: active)', wide: '(min-width: 821px)' }, (context) => {
    const { motion, forced, wide } = context.conditions!;
    const animated = motion && !forced;
    if (animated) mountReveals(page, initial, wide, context);
    return mountPageMotion(page, animated);
  });
  return animation;
}

function mountReveals(page: HTMLElement, initial: boolean, wide: boolean, context: gsap.Context) {
  const stage = page.querySelector<HTMLElement>('[data-stage]')!;
  const ambient = stage.querySelector<HTMLElement>('[data-ambient]');
  const light = stage.querySelector<HTMLElement>('[data-stage-light]');
  const heroShot = stage.querySelector<HTMLElement>('.view-screen, .screenshot');

  if (!location.hash && window.scrollY < 120) {
    const entrance = gsap.timeline({ defaults: { ease: 'power3.out' }, delay: initial ? 0.04 : 0.13 });
    entrance.from('[data-hero-beat]', { opacity: 0.42, y: wide ? 25 : 12, duration: 0.72, stagger: 0.075 });
    if (heroShot) entrance.from('[data-hero-visual]', { opacity: 0.63, y: wide ? 30 : 13, duration: 0.9 }, 0.15);
  }

  const drift = gsap.timeline({
    defaults: { ease: 'none' },
    scrollTrigger: { trigger: stage, start: 'top top', end: 'bottom top', scrub: true },
  });
  if (ambient) drift.to(ambient, { yPercent: wide ? 17 : 7, scale: wide ? 1.07 : 1.03 }, 0);
  if (light && heroShot) {
    drift.to(light, { xPercent: wide ? 9 : 4, scale: wide ? 1.2 : 1.08, opacity: 0.64 }, 0);
    drift.to(heroShot, { y: wide ? 12 : 5 }, 0);
  }

  const roots = [...page.querySelectorAll('.tour-entry, [data-reveal], [data-stagger]')]
    .filter((element) => element.matches('.tour-entry') || !element.closest('.tour-entry'));
  function targets(root: Element) {
    if (root.matches('.tour-entry')) {
      return [...root.querySelectorAll('[data-reveal], .screenshot, [data-stagger] > *')];
    }
    return root.hasAttribute('data-stagger') ? [...root.children] : [root];
  }
  if (!roots.length) return;
  gsap.set(roots.flatMap(targets), { opacity: 0.66, y: wide ? 20 : 9 });
  const play = context.add('revealBatch', (elements: Element[]) => {
    gsap.to(elements.flatMap(targets), { opacity: 1, y: 0, duration: wide ? 0.54 : 0.4, ease: 'power3.out', stagger: wide ? 0.043 : 0.02 });
  });
  ScrollTrigger.batch(roots, {
    start: 'top 94%',
    once: true,
    onEnter(elements) { play(elements); },
  });
}

swup.hooks.on('visit:start', (visit) => {
  visit.a11y.focus = visit.to.hash === '#download' ? '#download' : '#main';
});
