export function mountPicker(page: HTMLElement, signal?: AbortSignal) {
  const picker = page.querySelector<HTMLElement>('[data-view-picker]');
  if (picker) {
    picker.hidden = false;
    const buttons = [...picker.querySelectorAll<HTMLButtonElement>('button')];
    buttons.forEach((button) =>
      button.addEventListener(
        'click',
        () => {
          buttons.forEach((other) => other.setAttribute('aria-pressed', String(button === other)));
          page
            .querySelectorAll<HTMLElement>('[data-view]')
            .forEach((view) => (view.hidden = view.dataset.view !== button.dataset.switch));
        },
        { signal },
      ),
    );
  }
}
