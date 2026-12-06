import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import '../styles/story.css';
import { magneticSnap } from './scroll-snap';

const paletteStops = new WeakMap<HTMLElement, () => Map<HTMLElement, number>>();

export function storyScrollStops(page: HTMLElement) {
  return paletteStops.get(page)?.();
}

export function mountStory(page: HTMLElement) {
  const story = page.querySelector<HTMLElement>('[data-story]');
  if (!story) return;

  const stage = story.querySelector<HTMLElement>('[data-story-stage]')!;
  const nav = story.querySelector<HTMLElement>('[data-story-nav]')!;
  const controls = [...nav.querySelectorAll<HTMLButtonElement>('[data-story-select]')];
  const chapters = [...stage.querySelectorAll<HTMLElement>('[data-story-chapter]')].map((panel) => ({
    panel,
    copy: panel.querySelector<HTMLElement>('[data-story-copy]')!,
    image: panel.querySelector<HTMLElement>('[data-story-image]')!,
    glow: getComputedStyle(panel).getPropertyValue('--wash').trim(),
  }));
  const lastChapter = chapters.length - 1;
  if (lastChapter < 1 || controls.length !== chapters.length) return;

  const controller = new AbortController();
  story.dataset.storyDriven = '';
  nav.hidden = false;
  gsap.set(stage, { '--story-glow': chapters[0].glow });
  const upcoming = chapters.slice(1);
  gsap.set(upcoming.map(({ panel }) => panel), { autoAlpha: 0 });
  gsap.set(upcoming.map(({ copy }) => copy), { autoAlpha: 0, y: 40 });

  let activeChapter = -1;
  const timeline = gsap.timeline({ paused: true, onUpdate: updateChapter });

  for (let index = 1; index <= lastChapter; index++) {
    const previous = chapters[index - 1];
    const next = chapters[index];
    const start = index - 1 + 0.25;
    timeline
      .to(previous.copy, { autoAlpha: 0, y: -34, duration: 0.29, ease: 'power2.in' }, start)
      .to(previous.image, { scale: 0.92, y: -28, autoAlpha: 0.24, duration: 0.58, ease: 'power2.inOut' }, start)
      .to(stage, { '--story-glow': next.glow, duration: 0.63, ease: 'sine.inOut' }, start)
      .set(next.panel, { autoAlpha: 1 }, start + 0.08)
      .fromTo(next.image, { clipPath: 'inset(100% 0 0)', y: 42, scale: 1.05 }, {
        clipPath: 'inset(0% 0 0)', y: 0, scale: 1, duration: 0.56, ease: 'power3.inOut', immediateRender: false,
      }, start + 0.08)
      .to(next.copy, { autoAlpha: 1, y: 0, duration: 0.38, ease: 'power3.out' }, start + 0.3)
      .set(previous.panel, { autoAlpha: 0 }, start + 0.69);
  }
  timeline.to({}, { duration: 0.44 }, lastChapter);
  chapters.forEach((_, index) => timeline.addLabel(`chapter-${index}`, index === 0 ? 0.12 : index + 0.06));

  function updateChapter() {
    const index = Math.min(lastChapter, Math.floor(timeline.time() + 0.12));
    if (index === activeChapter) return;
    activeChapter = index;
    chapters.forEach(({ panel }, position) => {
      panel.inert = position !== index;
      if (position === index) controls[position].setAttribute('aria-current', 'step');
      else controls[position].removeAttribute('aria-current');
    });
  }
  updateChapter();

  const trigger = ScrollTrigger.create({
    animation: timeline,
    trigger: stage,
    start: () => `top ${page.querySelector('.header')!.getBoundingClientRect().height + 12}px`,
    end: () => `+=${Math.round(timeline.duration() * Math.max(265, window.innerHeight * 0.55) * 1.4)}`,
    pin: true,
    scrub: true,
    snap: magneticSnap(timeline, chapters.map((_, index) => `chapter-${index}`)),
    anticipatePin: 1,
  });

  paletteStops.set(page, () => {
    const distance = (trigger.end - trigger.start) / timeline.duration();
    return new Map(chapters.map(({ panel }, index) => [panel, trigger.start + index * distance]));
  });

  controls.forEach((control, index) => {
    control.addEventListener('click', () => {
      const time = index === 0 ? 0.12 : index + 0.06;
      const position = trigger.start + (trigger.end - trigger.start) * time / timeline.duration();
      window.scrollTo({ top: position, behavior: 'smooth' });
    }, { signal: controller.signal });
  });

  return () => {
    controller.abort();
    paletteStops.delete(page);
    delete story.dataset.storyDriven;
    nav.hidden = true;
    chapters.forEach(({ panel }) => { panel.inert = false; });
    controls.forEach((control) => control.removeAttribute('aria-current'));
  };
}
