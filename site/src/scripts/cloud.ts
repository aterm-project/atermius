import { mountPicker } from './picker';
import '@fontsource-variable/inter/wght.css';
import '@fontsource-variable/jetbrains-mono/wght.css';
import '../styles/global.css';
import '../styles/guide.css';
import '../styles/story.css';
import '../styles/cloud.css';
import { mountWorkspaceTour } from './workspace-tour';
import { plans } from '../content/core';
import { quote } from './estimate.mjs';

import { startSite } from './navigation';
import { ScrollTrigger } from 'gsap/ScrollTrigger';

startSite((page, signal, media) => {
  mountEstimate(page, signal);
  const controls = mountPicker(page, signal);
  const sky = page.querySelector<HTMLElement>('.sky');
  if (!controls || !sky) return;

  // A sticky stage uses the native scroll position. Touch, short screens and
  // reduced-motion users keep the same three buttons without the extra distance.
  media.add(
    '(min-width: 1041px) and (min-height: 660px) and (hover: hover) and (prefers-reduced-motion: no-preference) and (forced-colors: none)',
    () => {
      const stage = sky.querySelector<HTMLElement>('.skyline')!;
      const header = page.querySelector<HTMLElement>('.header')!;
      const last = controls.count - 1;
      const counter = page.querySelector<HTMLElement>('[data-route-counter]')!;
      let active = -1;
      const show = (index: number) => {
        if (index === active) return;
        controls.select(index);
        counter.textContent = index + 1 + ' / ' + controls.count;
        active = index;
      };
      const update = (self: ScrollTrigger) => {
        const index = Math.round(self.progress * last);
        show(index);
      };
      sky.dataset.routeDriven = '';
      const trigger = ScrollTrigger.create({
        trigger: sky,
        start: () => 'top ' + header.offsetHeight + 'px',
        end: () => '+=' + (sky.offsetHeight - stage.offsetHeight),
        onRefresh: update,
        onUpdate: update,
      });
      controls.onClick = (index) => {
        // Align the track instantly, so the sticky stage never sweeps through
        // intermediate choices when a visitor clicks from the first to the last.
        const top = trigger.start + ((trigger.end - trigger.start) * index) / last;
        window.scrollTo({ top, behavior: 'instant' });
        show(index);
      };
      return () => {
        controls.onClick = controls.select;
        delete sky.dataset.routeDriven;
      };
    },
  );
  return mountWorkspaceTour(page, signal, media);
});

function mountEstimate(page: HTMLElement, signal: AbortSignal) {
  const widget = page.querySelector<HTMLElement>('[data-estimate]');
  if (!widget) return;
  widget.hidden = false;
  page.querySelector<HTMLElement>('[data-calculator-link]')!.hidden = false;
  const zh = document.documentElement.lang.startsWith('zh');
  const need = widget.querySelector('select')!;
  const nodes = widget.querySelector('input')!;
  const result = widget.querySelector('output')!;
  const update = () => {
    const value = quote(plans, Number(need.value), nodes.valueAsNumber);
    if (!value) {
      result.innerText = zh ? '请输入 0 到 1000 之间的整数' : 'Enter a whole number from 0 to 1000';
      return;
    }
    const parts = value.pack.counts
      .map((n: number, i: number) => (n ? [1, 5, 10][i] + (zh ? ' 台包' : '-node pack') + ' × ' + n : ''))
      .filter(Boolean);
    result.innerText =
      [value.plan.name, ...parts].join(' + ') + '\nUSD ' + value.total + (zh ? ' / 30 天' : ' / 30 days');
  };
  widget.addEventListener('input', update, { signal });
  update();
}
