import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import Swup from 'swup';
import SwupHeadPlugin from '@swup/head-plugin';
import SwupA11yPlugin from '@swup/a11y-plugin';
import { mountPageMotion } from './page-motion';

gsap.registerPlugin(ScrollTrigger);

type Mount = (page: HTMLElement, signal: AbortSignal, media: gsap.MatchMedia) => void | (() => void);
const reduced = window.matchMedia('(prefers-reduced-motion: reduce), (forced-colors: active)');

export function startSite(mount: Mount) {
  const root = () => document.querySelector<HTMLElement>('#swup')!;
  const base = root().dataset.siteBase!;
  const swup = new Swup({
    containers: ['#swup'],
    animationSelector: '.transition-page',
    // The Cloud origin also serves the workspace, account portal and campaign redirects.
    ignoreVisit: (url, { el }) =>
      !!el?.closest('[data-no-swup]') || !new URL(url, location.href).pathname.startsWith(base),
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

  function setup(initial: boolean) {
    const page = root();
    document.documentElement.lang = page.lang;
    const controller = new AbortController();
    const { signal } = controller;
    const menus = [...page.querySelectorAll<HTMLDetailsElement>('[data-page-menu]')];
    page.addEventListener(
      'click',
      (event) => {
        const target = event.target as Element;
        for (const menu of menus) {
          if (menu.open && (target.closest('a') || !menu.contains(target))) menu.open = false;
        }
      },
      { signal },
    );
    page.addEventListener(
      'keydown',
      (event) => {
        if (event.key !== 'Escape' || page.querySelector('dialog[open]')) return;
        const menu = menus.find((item) => item.open);
        if (!menu) return;
        menu.open = false;
        menu.querySelector('summary')?.focus();
      },
      { signal },
    );

    const media = gsap.matchMedia(page);
    const teardown = mount(page, signal, media);
    media.add(
      {
        always: 'all',
        motion: '(prefers-reduced-motion: no-preference)',
        forced: '(forced-colors: active)',
        wide: '(min-width: 821px)',
      },
      (context) => {
        const { motion, forced, wide } = context.conditions!;
        const animated = motion && !forced;
        if (animated) reveal(page, initial, wide, context);
        return mountPageMotion(page, animated);
      },
    );

    // Font swaps, open answers and a changed quote all affect the scroll distance.
    let frame = 0;
    const observer = new ResizeObserver(() => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => ScrollTrigger.refresh());
    });
    observer.observe(page);
    return () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
      controller.abort();
      media.revert();
      if (typeof teardown === 'function') teardown();
    };
  }

  let dispose = setup(true);
  swup.hooks.before('content:replace', () => dispose());
  swup.hooks.on('page:view', (visit) => {
    dispose = setup(false);
    // Re-align links into a section after the pinned scenes have their final height.
    if (visit.to.hash && !visit.history.popstate) {
      swup.getAnchorElement(visit.to.hash)?.scrollIntoView();
    }
  });
  swup.hooks.on('visit:start', (visit) => {
    if (reduced.matches) visit.animation.animate = false;
    visit.a11y.focus = visit.to.hash === '#download' ? '#download' : '#main';
  });
  swup.hooks.before('scroll:anchor', (visit, { hash, options }) => {
    if (visit.from.url === visit.to.url && !visit.history.popstate && hash !== '#main' && !reduced.matches) {
      options.behavior = 'smooth';
    }
  });
}

function reveal(page: HTMLElement, initial: boolean, wide: boolean, context: gsap.Context) {
  const stage = page.querySelector<HTMLElement>('[data-stage]');
  const visual = stage?.querySelector<HTMLElement>('[data-hero-visual]');
  if (stage && !location.hash && window.scrollY < 120) {
    const entrance = gsap.timeline({ defaults: { ease: 'power3.out' }, delay: initial ? 0.04 : 0.09 });
    entrance.from(stage.querySelectorAll('[data-hero-beat]'), {
      opacity: 0.38,
      y: wide ? 26 : 13,
      duration: 0.7,
      stagger: 0.07,
    });
    if (visual) entrance.from(visual, { opacity: 0.5, y: wide ? 32 : 15, duration: 0.84 }, 0.12);
  }

  const ambient = stage?.querySelector<HTMLElement>('[data-ambient]');
  if (stage && ambient) {
    gsap.to(ambient, {
      yPercent: wide ? 17 : 7,
      scale: wide ? 1.07 : 1.03,
      ease: 'none',
      scrollTrigger: { trigger: stage, start: 'top top', end: 'bottom top', scrub: true },
    });
  }
  const foreground = stage?.querySelector<HTMLElement>('.view-screen, .screenshot');
  if (stage && foreground) {
    gsap.to(foreground, {
      y: wide ? 16 : 6,
      ease: 'none',
      scrollTrigger: { trigger: stage, start: 'top top', end: 'bottom top', scrub: true },
    });
  }

  const items = [...page.querySelectorAll('[data-reveal], [data-stagger] > *, .tour-entry .screenshot')];
  if (!items.length) return;
  // scrollIntoView measures the current transform. Keep anchors stationary
  // while their contents are entering so the header never covers a link target.
  gsap.set(items, { opacity: 0.46, y: (_, item: Element) => (item.id ? 0 : wide ? 30 : 14) });
  const play = context.add('revealBatch', (elements: Element[]) => {
    gsap.to(elements, {
      opacity: 1,
      y: 0,
      duration: wide ? 0.58 : 0.42,
      ease: 'power3.out',
      stagger: wide ? 0.065 : 0.035,
      clearProps: 'opacity,transform',
    });
  });
  ScrollTrigger.batch(items, {
    start: 'top 94%',
    once: true,
    batchMax: 5,
    onEnter(elements) {
      play(elements);
    },
    onEnterBack(elements) {
      play(elements);
    },
  });
}
