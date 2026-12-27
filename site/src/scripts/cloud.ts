import { mountPicker } from './picker';
import '@fontsource-variable/inter/wght.css';
import '@fontsource-variable/jetbrains-mono/wght.css';
import '../styles/global.css';
import '../styles/guide.css';
import '../styles/cloud.css';
import { plans } from '../content/core';
import { quote } from './estimate.mjs';

const menu = document.querySelector<HTMLDetailsElement>('.mobile-nav')!;
document.addEventListener('click', (event) => {
  if (!menu.contains(event.target as Node)) menu.open = false;
});
document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && menu.open) {
    menu.open = false;
    menu.querySelector('summary')?.focus();
  }
});
mountPicker(document.body);
const widget = document.querySelector<HTMLElement>('[data-estimate]');
if (widget) {
  widget.hidden = false;
  document.querySelector<HTMLElement>('[data-calculator-link]')!.hidden = false;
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
  widget.addEventListener('input', update);
  update();
}
