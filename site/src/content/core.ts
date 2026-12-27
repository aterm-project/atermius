import type { Lang } from '../i18n';

export type Pair = [string, string];
export type Section = [Pair, Pair];
export type Topic = {
  slug: string;
  shot: string;
  title: Pair;
  intro: Pair;
  sections: Section[];
  tip: Pair;
  related: string[];
  doc?: string;
  command?: string;
  plan?: string;
};
export const text = (pair: Pair, lang: Lang) => pair[lang === 'zh' ? 1 : 0];
export const part = (en: string, zh: string, body: string, translated: string): Section => [
  [en, zh],
  [body, translated],
];
export const groups: Record<string, Pair> = {
  download: ['Downloads', '下载安装'],
  guides: ['Practical guides', '操作指南'],
  features: ['Features', '功能详解'],
  solutions: ['Use cases', '应用场景'],
  plans: ['Plans', '套餐指南'],
  compare: ['Comparisons', '选型对比'],
  partners: ['Partners', '推广合作'],
};
export const glyphs: Record<string, string> = {
  download: 'download',
  guides: 'book-open',
  features: 'layers',
  solutions: 'compass',
  plans: 'package',
  compare: 'columns',
  partners: 'link',
};
export const plans = [
  {
    key: 'free',
    name: 'Free',
    price: 0,
    vaults: 1,
    links: 0,
    nodes: 0,
    seats: 1,
    for: ['Keep your login details in sync', '让多台设备共用登录资料'],
  },
  {
    key: 'basic',
    name: 'Basic',
    price: 3,
    vaults: 25,
    links: 16,
    nodes: 1,
    seats: 1,
    for: ['Connect through a device you own', '借助自己的设备进入远端网络'],
  },
  {
    key: 'pro',
    name: 'Pro',
    price: 9,
    vaults: 75,
    links: 32,
    nodes: 5,
    seats: 1,
    for: ['Keep SSH running in the cloud', '云端保持 SSH，定时巡检节点'],
  },
  {
    key: 'business',
    name: 'Business',
    price: 29,
    vaults: 200,
    links: 64,
    nodes: 20,
    seats: 3,
    for: ['Share an on-call workspace', '团队协作，审批共享访问'],
  },
] as const;
export const markers: Record<string, Pair> = {
  home: ['Saved hosts in the Atermius workspace', 'Atermius 工作区中的已保存主机'],
  split: ['Four SSH sessions in a split terminal', '分屏终端中的四个 SSH 会话'],
  terminal: ['SSH terminal with highlighted log output', 'SSH 终端中的日志高亮'],
  files: ['Remote directories and transfers in the SFTP browser', 'SFTP 文件管理器中的远程目录与传输'],
  keychain: ['SSH key and credential manager', 'SSH 密钥与登录凭据管理'],
  'mobile-home': ['Grouped hosts in the mobile client', '移动端的主机分组'],
  'quick-connect': ['Host search and SSH quick connect', '主机搜索与 SSH 快速连接'],
  'jump-host': ['Connection path through a jump host', '经跳板主机连接的路径设置'],
  'session-logs': ['Saved session history in the terminal', '终端会话历史'],
  'desktop-setup': ['Remote desktop connection settings', '远程桌面连接设置'],
  'settings-theme': ['Terminal theme settings', '终端主题设置'],
  snippets: ['Reusable commands in the snippets panel', '快捷指令中的常用命令'],
  forwarding: ['Port forwarding configurations', '端口转发配置'],
  signin: ['Atermius account sign-in', 'Atermius 账户登录页'],
  sync: ['Synchronization settings on a signed-in device', '已登录设备的同步设置'],
  admin: ['Atermius instance administration', 'Atermius 实例管理界面'],
};

export function entry(
  slug: string,
  shot: string,
  title: Pair,
  intro: Pair,
  sections: Section[],
  tip: Pair,
  related: string[],
  extra: Partial<Pick<Topic, 'doc' | 'command' | 'plan'>> = {},
): Topic {
  return { slug, shot, title, intro, sections, tip, related, ...extra };
}
