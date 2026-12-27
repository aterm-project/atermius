import { cp, mkdir, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { transform } from '@astrojs/compiler-rs';
import { createRenderer } from '@astrojs/runtime/render';
import { build } from 'esbuild';
import sharp from 'sharp';
import { basePath, site, cloudSite, cloudBase } from '../astro.config.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const dist = path.join(root, 'dist');
const media = path.join(dist, 'media');
const shotDir = path.join(root, 'src/assets/shots');
const pageEntries = {
  overview: 'src/pages/index.astro',
  tour: 'src/pages/[tour].astro',
  catalog: 'src/tour.ts',
  library: 'src/content/library.ts',
  article: 'src/pages/library.astro',
  cloud: 'src/pages/cloud.astro',
};

const astroTemplates = {
  name: 'astro-templates',
  setup(builder) {
    builder.onLoad({ filter: /\.astro$/ }, async ({ path: filename }) => {
      const result = transform(await readFile(filename, 'utf8'), {
        filename,
        internalURL: '@astrojs/runtime/compiler-runtime',
        resolvePath: (specifier) => specifier,
        compact: true,
      });
      const errors = result.diagnostics.filter(({ severity }) => severity === 'error');
      if (errors.length) {
        throw new Error(errors.map(({ text }) => `${filename}: ${text}`).join('\n'));
      }
      return { contents: result.code, loader: 'ts' };
    });
  },
};

async function buildScreenshots() {
  await mkdir(media, { recursive: true });
  const names = (await readdir(shotDir)).filter((file) => file.endsWith('.png')).sort();
  const pairs = await Promise.all(
    names.map(async (file) => {
      const name = path.basename(file, '.png');
      const source = path.join(shotDir, file);
      const { width, height } = await sharp(source).metadata();
      const timestamp = (await stat(source)).mtimeMs;
      const widths = [...new Set([640, 1080, 1600, 2200, width].filter((size) => size <= width))];
      const variants = await Promise.all(
        widths.map(async (size) => {
          const filename = `${name}-${size}.webp`;
          await resizeIfNeeded(path.join(media, filename), timestamp, () =>
            sharp(source).resize({ width: size }).webp({ quality: 87 }).toFile(path.join(media, filename)),
          );
          return { width: size, url: basePath + 'media/' + filename };
        }),
      );
      return [name, { width, height, variants, full: variants.at(-1).url }];
    }),
  );
  return Object.fromEntries(pairs);
}

async function resizeIfNeeded(destination, sourceTimestamp, resize) {
  const previous = await stat(destination).catch((error) => {
    if (error.code !== 'ENOENT') throw error;
  });
  if (!previous || previous.mtimeMs < sourceTimestamp) await resize();
}

const cloudRoot = path.join(root, 'cloud-dist');

function sitemap(origin, entries) {
  const translations = (links) =>
    Object.entries(links)
      .map(([locale, url]) => '<xhtml:link rel="alternate" hreflang="' + locale + '" href="' + url + '"/>')
      .join('');
  const urls = entries.map(
    ([url, , alternatives]) => '<url><loc>' + origin + url + '</loc>' + translations(alternatives) + '</url>',
  );
  return (
    '<?xml version="1.0" encoding="UTF-8"?>\n' +
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">\n' +
    urls.join('\n') +
    '\n</urlset>\n'
  );
}

async function renderSite(hosted, modules, images) {
  const origin = hosted ? cloudSite : site;
  const prefix = hosted ? cloudBase : basePath;
  const directory = hosted ? path.join(cloudRoot, cloudBase) : dist;
  const browser = await build({
    absWorkingDir: root,
    entryPoints: [hosted ? 'src/scripts/cloud.ts' : 'src/scripts/motion.ts'],
    outdir: path.join(directory, 'assets'),
    entryNames: 'site-[hash]',
    assetNames: '[name]-[hash]',
    bundle: true,
    minify: true,
    format: 'esm',
    target: 'es2022',
    loader: { '.woff2': 'file' },
    metafile: true,
    logLevel: 'warning',
  });
  const outputs = Object.keys(browser.metafile.outputs);
  const asset = (ext) => prefix + 'assets/' + path.basename(outputs.find((file) => file.endsWith(ext)));
  const screenshots = hosted
    ? JSON.parse(JSON.stringify(images).replaceAll(basePath + 'media/', prefix + 'media/'))
    : images;
  const assets = { screenshots, css: asset('.css'), script: asset('.js') };
  await cp(path.join(root, 'public'), directory, { recursive: true });
  await cp(path.join(root, 'node_modules/feather-icons/LICENSE'), path.join(directory, 'feather-license.txt'));
  const targetMedia = path.join(directory, 'media');
  if (hosted) await cp(media, targetMedia, { recursive: true, filter: (file) => !file.endsWith('.jpg') });
  await Promise.all(
    Object.keys(images).map(async (name) => {
      const source = path.join(shotDir, name + '.png');
      const share = path.join(targetMedia, 'share-' + name + '.jpg');
      await resizeIfNeeded(share, (await stat(source)).mtimeMs, () =>
        sharp(source)
          .resize(1200, 630, { fit: 'contain', background: hosted ? '#27231f' : '#0b0c1b' })
          .tint(hosted ? '#baaa99' : '#a0b0d0')
          .jpeg({ quality: 88 })
          .toFile(share),
      );
    }),
  );

  const renderer = createRenderer({ site: origin, base: prefix });
  const routes = modules.library.routes(hosted);
  const entries = await Promise.all(
    ['zh', 'en'].flatMap((lang) =>
      routes.map(async (page) => {
        const suffix = page ? page + '/' : '';
        const localized = (lang === 'zh' ? 'zh/' : '') + suffix;
        const url = prefix + localized;
        const request = new Request(new URL(url, origin));
        const props = { lang, base: prefix, assets, group: page, hosted, page };
        const template = hosted
          ? !page || page === 'pricing'
            ? modules.cloud
            : modules.article
          : !page
            ? modules.overview
            : modules.catalog.tourGroups.includes(page)
              ? modules.tour
              : modules.article;
        const html = await renderer.renderToString(template.default, { props, request });
        await mkdir(path.join(directory, localized), { recursive: true });
        await writeFile(path.join(directory, localized, 'index.html'), html);
        const name = (lang === 'zh' ? '中文 · ' : 'EN · ') + modules.library.titleFor(page, lang, hosted);
        const en = origin + prefix + suffix;
        return [url, name, { en, 'zh-CN': origin + prefix + 'zh/' + suffix, 'x-default': en }];
      }),
    ),
  );
  await writeFile(path.join(hosted ? cloudRoot : dist, 'sitemap.xml'), sitemap(origin, entries));
  if (hosted) {
    await writeFile(
      path.join(directory, 'destinations.json'),
      JSON.stringify(entries.map(([url, name]) => [url, name])),
    );
    await writeFile(
      path.join(cloudRoot, 'robots.txt'),
      'User-agent: *\nAllow: /cloud/\nDisallow: /api/\nDisallow: /r/\nSitemap: ' + origin + '/sitemap.xml\n',
    );
  } else await writeFile(path.join(dist, '.nojekyll'), '');
  console.log('Built', entries.length, 'pages at', origin + prefix);
}

export async function buildSite({ clean = false } = {}) {
  if (clean) for (const dir of [dist, cloudRoot]) await rm(dir, { recursive: true, force: true });
  const [images, templates] = await Promise.all([
    buildScreenshots(),
    build({
      absWorkingDir: root,
      entryPoints: pageEntries,
      outdir: dist,
      bundle: true,
      write: false,
      platform: 'node',
      format: 'esm',
      target: 'node22',
      plugins: [astroTemplates],
      logLevel: 'warning',
    }),
  ]);
  const modules = Object.fromEntries(
    await Promise.all(
      templates.outputFiles.map(async (file) => {
        const moduleUrl = 'data:text/javascript;base64,' + Buffer.from(file.contents).toString('base64');
        return [path.basename(file.path, '.js'), await import(moduleUrl)];
      }),
    ),
  );
  await Promise.all([false, true].map((hosted) => renderSite(hosted, modules, images)));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await buildSite({ clean: true });
}
