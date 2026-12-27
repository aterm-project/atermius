export function mountPicker(page: HTMLElement, signal: AbortSignal) {
  const picker = page.querySelector<HTMLElement>('[data-view-picker]');
  if (!picker) return;
  const buttons = [...picker.querySelectorAll<HTMLButtonElement>('button')];
  const views = [...page.querySelectorAll<HTMLElement>('[data-view]')];
  const select = (index: number) => {
    buttons.forEach((button, i) => button.setAttribute('aria-pressed', String(index === i)));
    views.forEach((view) => (view.hidden = view.dataset.view !== buttons[index].dataset.switch));
  };
  const controls = { select, onClick: select, count: buttons.length };
  buttons.forEach((button, index) => button.addEventListener('click', () => controls.onClick(index), { signal }));
  picker.hidden = false;
  return controls;
}
