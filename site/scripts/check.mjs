import { readFile, readdir, stat } from 'node:fs/promises';
import { resolve, relative } from 'node:path';
import assert from 'node:assert/strict';
import { site, basePath, cloudSite, cloudBase } from '../astro.config.mjs';
import { quote } from '../src/scripts/estimate.mjs';

const plans = [
  { price: 0, nodes: 0 },
  { price: 3, nodes: 1 },
  { price: 9, nodes: 5 },
  { price: 29, nodes: 20 },
];
for (const [need, nodes, price] of [
  [0, 0, 0],
  [0, 1, 3],
  [1, 3, 5],
  [1, 6, 7],
  [1, 11, 10],
  [2, 1, 9],
  [2, 14, 16],
  [3, 21, 30],
  [3, 35, 40],
]) {
  assert.equal(quote(plans, need, nodes).total, price);
}
for (const n of [-1, 1.5, NaN, 1001]) assert.equal(quote(plans, 0, n), null);

const pages = new Map();
const roots = [site + basePath, cloudSite + cloudBase];
const contents = (path) => readFile(path, 'utf8');
const titles = new Set(),
  descriptions = new Set();
for (const hosted of [false, true]) {
  const prefix = roots[Number(hosted)];
  const base = resolve(hosted ? 'cloud-dist' : 'dist');
  const dir = hosted ? resolve(base, '.' + cloudBase) : base;
  const sitemap = await contents(resolve(base, 'sitemap.xml'));
  const listed = Array.from(sitemap.matchAll(/<loc>([^<]+)<\/loc>/g), (m) => m[1]);
  const entries = (await readdir(dir, { recursive: true })).filter((f) => f.endsWith('index.html'));
  assert.deepEqual(listed.sort(), entries.map((f) => prefix + f.slice(0, -10)).sort());
  assert.equal((sitemap.match(/<xhtml:link /g) || []).length, 3 * entries.length);
  if (hosted) {
    const targets = JSON.parse(await contents(resolve(dir, 'destinations.json')));
    assert.deepEqual(targets.map(([path]) => cloudSite + path).sort(), listed);
    assert.ok(
      targets.every(([path, label]) => /^\/cloud\/(?:[a-z0-9-]+\/)*$/.test(path) && path.length <= 128 && label),
    );
    assert.ok((await contents(resolve(base, 'robots.txt'))).includes('Sitemap: ' + cloudSite + '/sitemap.xml'));
  }
  for (const file of entries) {
    const url = prefix + file.slice(0, -10);
    const html = await contents(resolve(dir, file));
    const one = (regexp) => {
      const matches = [...html.matchAll(regexp)];
      assert.equal(matches.length, 1, url + ' ' + regexp);
      return matches[0][1];
    };
    assert.equal(one(/<meta name="theme-color" content="([^"]+)"/g), hosted ? '#faf8f3' : '#0b0c1b');
    if (['index.html', 'zh/index.html'].includes(file)) {
      one(/data-mcp-demo(?=[ >])/g);
      one(/data-lightbox(?=[ >])/g);
      assert.equal([...html.matchAll(/data-story-chapter(?=[ >])/g)].length, 5);
      for (const platform of ['macos', 'windows', 'linux', 'ios', 'android', 'web']) {
        assert.ok(html.includes('/download/' + platform + '/"'), url + ' missing ' + platform);
      }
    }
    if (hosted && ['index.html', 'zh/index.html', 'pricing/index.html', 'zh/pricing/index.html'].includes(file)) {
      const pricing = file.endsWith('pricing/index.html');
      const sections = [...html.matchAll(/<section\b[^>]*? id="([^"]+)"/g)].map((match) => match[1]);
      const order = pricing
        ? ['plans', 'estimate', 'compare', 'faq', 'start']
        : ['workspace', 'features', 'mcp', 'solutions', 'plans', 'faq', 'start'];
      assert.deepEqual(
        sections.filter((key) => order.includes(key)),
        order,
        url + ' section order',
      );
    }
    if (hosted && ['index.html', 'zh/index.html'].includes(file)) {
      const shortcuts = one(/<nav class="hero-notes"[^>]*>([\s\S]*?)<\/nav>/g);
      assert.deepEqual(
        [...shortcuts.matchAll(/href="#([^"]+)"/g)].map((m) => m[1]),
        ['workspace', 'mcp', 'solutions'],
      );
      const scenarios = one(/<nav aria-labelledby="solutions-heading"[^>]*>([\s\S]*?)<\/nav>/g);
      const tiers = [...scenarios.matchAll(/<strong>([^<]+)<\/strong>/g)].map((m) => m[1]);
      const tierOrder = ['Free', 'Basic', 'Pro', 'Business'];
      assert.deepEqual([...new Set(tiers)], tierOrder, url + ' scenario coverage');
      assert.deepEqual(
        tiers,
        [...tiers].sort((a, b) => tierOrder.indexOf(a) - tierOrder.indexOf(b)),
        url,
      );
      assert.ok(html.includes('href="#plans"') && html.includes('pricing/#estimate"'));
      assert.equal([...html.matchAll(/class="route-scene"/g)].length, 3);
      const ids = [...html.matchAll(/ id="([^"]+)"/g)].map((match) => match[1]);
      assert.equal(new Set(ids).size, ids.length, url + ' duplicate identifiers');
      for (const match of html.matchAll(/(?:<use href="#|url\(#)([a-z-]+)/g)) {
        assert.ok(ids.includes(match[1]), url + ' missing diagram component ' + match[1]);
      }
    }
    assert.ok(
      html.includes('id="swup" data-site-base="' + new URL(prefix).pathname + '"'),
      url + ' missing navigation root',
    );
    one(/data-reading-progress(?=[ >])/g);
    one(/data-stage(?=[ >])/g);
    const title = one(/<title>([^<]+)<\/title>/g);
    const description = one(/<meta name="description" content="([^"]+)"/g);
    one(/<h1[ >]/g);
    assert.ok(!titles.has(title) && !descriptions.has(description), url + ' duplicate metadata');
    titles.add(title);
    descriptions.add(description);
    assert.equal(one(/<link rel="canonical" href="([^"]+)"/g), url);
    assert.equal(one(/property="og:url" content="([^"]+)"/g), url);
    const en = prefix + file.replace(/^zh\//, '').slice(0, -10);
    const zh = prefix + 'zh/' + en.slice(prefix.length);
    for (const [lang, href] of [
      ['en', en],
      ['zh-CN', zh],
      ['x-default', en],
    ]) {
      assert.ok(html.includes('hreflang="' + lang + '" href="' + href + '"'), url + ' ' + lang);
    }
    const schema = JSON.parse(one(/type="application\/ld\+json"[^>]*>([\s\S]*?)<\/script>/g));
    assert.ok(
      schema['@graph'].some((x) => x.url === url),
      url,
    );
    assert.ok(!html.includes('undefined') && !html.includes('noindex'), url);
    for (const img of html.matchAll(/<img [^>]+>/g)) {
      if (!img[0].includes('data-lightbox-image')) assert.match(img[0], / alt="[^"]+"/);
    }
    const links = [];
    for (const value of html.matchAll(
      /<(?:a|img|script|link|meta)\s[^>]*?(?:href|src|property="og:image" content)="([^"]+)"/g,
    )) {
      const target = new URL(value[1], url);
      const link = target.origin + target.pathname;
      if (!roots.some((origin) => link.startsWith(origin))) continue;
      if (link.endsWith('/')) {
        if (!value[0].startsWith('<a ')) continue;
        links.push([link, target.hash]);
      } else {
        assert.ok(link.startsWith(prefix), link);
        const asset = resolve(dir, link.slice(prefix.length));
        assert.ok(!relative(dir, asset).startsWith('..') && (await stat(asset)).size > 0, asset);
      }
    }
    pages.set(url, { links, html });
  }
  console.log(entries.length, 'HTML files verified at', prefix);
}
for (const root of roots) {
  const seen = new Set([root]);
  for (const url of seen) {
    for (const [link, hash] of pages.get(url).links) {
      assert.ok(pages.has(link), url + ' → ' + link);
      if (hash) assert.ok(pages.get(link).html.includes('id="' + hash.slice(1) + '"'), url + ' → ' + link + hash);
      if (link.startsWith(root)) seen.add(link);
    }
  }
  const orphans = [...pages.keys()].filter((url) => url.startsWith(root) && !seen.has(url));
  assert.deepEqual(orphans, []);
}
console.log(
  'All pages reachable. Links, assets, locales, metadata, sitemaps, campaign paths and 30-day estimates passed.',
);
