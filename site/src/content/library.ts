import { text, groups, type Topic } from './core';
import { clients } from './clients';
import { howtos } from './howtos';
import { features } from './features';
import { cases } from './cases';
import { offers } from './offers';
import { tour, tourGroups } from '../tour';
import type { Lang } from '../i18n';

export const product: Topic[] = [...clients, ...howtos];
export const cloud: Topic[] = [...offers, ...features, ...cases];
export function routes(hosted: boolean) {
  const topics = hosted ? cloud : product;
  const hubs = [...new Set(topics.map((t) => t.slug.split('/')[0]))];
  return ['', ...(hosted ? ['pricing'] : tourGroups), ...hubs, ...topics.map((t) => t.slug)];
}
export const titleFor = (key: string, lang: Lang, hosted: boolean) => {
  if (!key) return hosted ? 'Atermius Cloud' : 'Atermius';
  if (key === 'pricing') return lang === 'zh' ? '套餐与价格' : 'Pricing';
  if (groups[key]) return text(groups[key], lang);
  const article = (hosted ? cloud : product).find((a) => a.slug === key);
  if (article) return text(article.title, lang);
  if (!hosted && key in tour) return tour[key as keyof typeof tour][lang].label;
  throw Error('Unknown route: ' + key);
};
