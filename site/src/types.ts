export interface Screenshot {
  width: number;
  height: number;
  full: string;
  variants: { width: number; url: string }[];
}

export interface SiteAssets {
  screenshots: Record<string, Screenshot>;
  css: string;
  script: string;
}
