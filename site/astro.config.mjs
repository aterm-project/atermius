export const site = new URL(process.env.SITE_URL ?? 'https://aterm-project.github.io').origin;
export const base = '/' + (process.env.SITE_BASE ?? '/atermius').split('/').filter(Boolean).join('/');
export const basePath = base === '/' ? '/' : base + '/';
