export const site = new URL(process.env.SITE_URL ?? 'https://aterm-project.github.io').origin;
export const base = '/' + (process.env.SITE_BASE ?? '/atermius').split('/').filter(Boolean).join('/');
export const basePath = base === '/' ? '/' : base + '/';
export const cloudSite = new URL(process.env.CLOUD_SITE_URL ?? 'https://business.kirito.cc').origin;
export const cloudBase = '/cloud/';
