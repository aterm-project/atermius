import { mountPicker } from './picker';
import '@fontsource-variable/inter/wght.css';
import '@fontsource-variable/jetbrains-mono/wght.css';
import '../styles/global.css';
import '../styles/guide.css';
import '../styles/story.css';
import { startSite } from './navigation';
import { mountMcpDemo } from './mcp-motion';
import { mountStory } from './story-motion';

startSite((page, signal, animation) => {
  mountPicker(page, signal);
  const lightbox = page.querySelector<HTMLDialogElement>('[data-lightbox]')!;
  const lightboxImage = lightbox.querySelector<HTMLImageElement>('[data-lightbox-image]')!;
  const shotStatus = lightbox.querySelector<HTMLElement>('[data-shot-status]')!;
  const original = lightbox.querySelector<HTMLAnchorElement>('[data-original]')!;
  let lastShot: HTMLAnchorElement | null = null;
  let fullSize: HTMLImageElement | undefined;
  let loadingTimer = 0;

  const clearImageFeedback = () => {
    window.clearTimeout(loadingTimer);
    fullSize = undefined;
    shotStatus.textContent = '';
    shotStatus.hidden = true;
  };

  page.addEventListener(
    'click',
    (event) => {
      const target = event.target as Element;
      const link = target.closest<HTMLAnchorElement>('a[data-shot]');
      if (
        !link ||
        event.defaultPrevented ||
        event.button !== 0 ||
        event.metaKey ||
        event.ctrlKey ||
        event.shiftKey ||
        event.altKey
      )
        return;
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
      const image = (fullSize = new Image());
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
    },
    { signal },
  );

  lightbox.addEventListener(
    'click',
    (event) => {
      if (event.target === lightbox || (event.target as Element).closest('[data-close]')) lightbox.close();
    },
    { signal },
  );

  lightbox.addEventListener(
    'close',
    () => {
      clearImageFeedback();
      lightboxImage.removeAttribute('src');
      lastShot?.focus({ preventScroll: true });
    },
    { signal },
  );

  animation.add(
    {
      always: 'all',
      motion: '(prefers-reduced-motion: no-preference)',
      forced: '(forced-colors: active)',
    },
    (context) => {
      const { motion, forced } = context.conditions!;
      return mountMcpDemo(page, motion && !forced);
    },
  );
  animation.add(
    {
      pinned: '(prefers-reduced-motion: no-preference) and (min-width: 961px) and (min-height: 620px)',
      forced: '(forced-colors: active)',
    },
    (context) => {
      if (context.conditions?.pinned && !context.conditions.forced) return mountStory(page);
    },
  );

  return () => {
    clearImageFeedback();
    if (lightbox.open) lightbox.close();
  };
});
