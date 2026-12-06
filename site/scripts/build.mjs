import { cp, mkdir, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { transform } from '@astrojs/compiler-rs';
import { createRenderer } from '@astrojs/runtime/render';
import { build } from 'esbuild';
import sharp from 'sharp';
import { basePath, site } from '../astro.config.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));
const dist = path.join(root, 'dist');
const media = path.join(dist, 'media');
const shotDir = path.join(root, 'src/assets/shots');
const pageEntries = {
  overview: 'src/pages/index.astro',
  tour: 'src/pages/[tour].astro',
  catalog: 'src/tour.ts',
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
  const pairs = await Promise.all(names.map(async (file) => {
    const name = path.basename(file, '.png');
    const source = path.join(shotDir, file);
    const { width, height } = await sharp(source).metadata();
    const timestamp = (await stat(source)).mtimeMs;
    const widths = [...new Set([640, 1080, 1600, 2200, width].filter((size) => size <= width))];
    const variants = await Promise.all(widths.map(async (size) => {
      const filename = `${name}-${size}.webp`;
      await resizeIfNeeded(path.join(media, filename), timestamp, () =>
        sharp(source).resize({ width: size }).webp({ quality: 87 }).toFile(path.join(media, filename)),
      );
      return { width: size, url: basePath + 'media/' + filename };
    }));
    return [name, { width, height, variants, full: variants.at(-1).url }];
  }));
  const cover = path.join(shotDir, 'split.png');
  const social = path.join(media, 'workspace.jpg');
  await resizeIfNeeded(social, (await stat(cover)).mtimeMs, () =>
    sharp(cover).resize({ width: 1200 }).jpeg({ quality: 88 }).toFile(social),
  );
  return Object.fromEntries(pairs);
}

async function resizeIfNeeded(destination, sourceTimestamp, resize) {
  const previous = await stat(destination).catch((error) => {
    if (error.code !== 'ENOENT') throw error;
  });
  if (!previous || previous.mtimeMs < sourceTimestamp) await resize();
}

export async function buildSite({ clean = false } = {}) {
  if (clean) await rm(dist, { recursive: true, force: true });
  await mkdir(dist, { recursive: true });
  const [screenshots, browser, templates] = await Promise.all([
    buildScreenshots(),
    build({
      absWorkingDir: root,
      entryPoints: ['src/scripts/motion.ts'],
      outdir: path.join(dist, 'assets'),
      entryNames: 'site-[hash]',
      assetNames: '[name]-[hash]',
      bundle: true,
      minify: true,
      format: 'esm',
      target: 'es2022',
      loader: { '.woff2': 'file' },
      metafile: true,
      logLevel: 'warning',
    }),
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
    cp(path.join(root, 'public'), dist, { recursive: true }),
    cp(path.join(root, 'node_modules/feather-icons/LICENSE'), path.join(dist, 'feather-license.txt')),
  ]);
  const outputs = Object.keys(browser.metafile.outputs);
  const stylesheet = outputs.find((file) => file.endsWith('.css'));
  const script = outputs.find((file) => file.endsWith('.js'));
  const assetUrl = (file) => basePath + 'assets/' + path.basename(file);
  const assets = { screenshots, css: assetUrl(stylesheet), script: assetUrl(script) };
  const modules = Object.fromEntries(await Promise.all(templates.outputFiles.map(async (file) => {
    const moduleUrl = 'data:text/javascript;base64,' + Buffer.from(file.contents).toString('base64');
    return [path.basename(file.path, '.js'), await import(moduleUrl)];
  })));
  const routes = ['', ...modules.catalog.tourGroups.map((group) => group + '/')];
  const renderer = createRenderer({ site, base: basePath });

  await Promise.all(['en', 'zh'].flatMap((lang) => routes.map(async (route) => {
    const localized = (lang === 'zh' ? 'zh/' : '') + route;
    const directory = path.join(dist, localized);
    const request = new Request(new URL(basePath + localized, site));
    const props = { lang, base: basePath, assets, group: route.slice(0, -1) };
    const html = await renderer.renderToString((route ? modules.tour : modules.overview).default, { props, request });
    await mkdir(directory, { recursive: true });
    await writeFile(path.join(directory, 'index.html'), html);
  })));
  await writeFile(path.join(dist, '.nojekyll'), '');
  console.log(`Built ${routes.length * 2} pages at ${basePath}`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await buildSite({ clean: true });
}
