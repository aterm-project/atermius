# Atermius public websites

The [product site](https://aterm-project.github.io/atermius/) covers the native clients, self-hosting, installation and practical guides. [Atermius Cloud](https://business.kirito.cc/cloud/) covers hosted features, use cases, USD pricing, comparisons and referrals. Both have corresponding Simplified Chinese URLs under `zh/`. The Cloud host keeps its root for the workspace and its private portals under `/user` and `/admin`.

## Build and check

Use Node.js 22.12 or later.

```bash
cd site
npm ci
npm run build
npm test
```

The build writes the product site to `dist/` and the hosted files to `cloud-dist/`. Set `SITE_URL`, `SITE_BASE` and `CLOUD_SITE_URL` before building to change canonical URLs. Both outputs include a sitemap with reciprocal language links. The Cloud output includes a host-level robots file and `cloud/destinations.json` for the referral and advertising selector. Only published internal page directories can be used for campaign links.

Use `./deploy.sh` for the existing GitHub Pages branch. The business branch includes the Cloud files in its web build after Flutter creates the workspace cache manifest. Deploy the Cloud files and their root-level sitemap and robots file with the correct API and portal build. Keep the workspace and its downloads in place. Check published URLs with `X-Art-Check: 1`.

## Authoring

Add both languages in the same topic in `src/content/`. Choose a real product screenshot, provide a practical use case and link to related tasks. Keep hosted prices and eligibility aligned with the subscription catalog. The build derives category pages, navigation, canonical URLs and campaign choices from the route list. The static checks cover link reachability, assets, duplicate metadata, both languages and cost estimates.

The build uses Astro's standalone compiler and render runtime for `.astro` templates, Feather for interface icons, esbuild for CSS and browser JavaScript, and Sharp for responsive screenshots. Both sites use Swup for transitions, metadata, in-page navigation and focus. Each public root declares its own path prefix so the workspace and billing portal receive ordinary browser navigations. The desktop Cloud overview steps through three connection routes as the visitor scrolls. Short viewports, touch devices and reduced motion use the same buttons without pinning the page. GSAP ScrollTrigger drives the reading progress, the five-chapter overview, and the color transitions between sections. The site's motion respects the operating system's reduced-motion preference. The generated pages and links also work with JavaScript disabled.

## Content and screenshots

| Path | Contents |
| --- | --- |
| `src/i18n.ts` | Bilingual navigation, overview, downloads, and accessibility labels |
| `src/tour.ts` | Tour routes, localized entries, screenshot IDs, and documentation links |
| `src/components/` | Shared shell, overview, tour layouts, icons, and screenshot frame |
| `src/styles/global.css` | Layout, type, color, active states, and responsive styles |
| `src/styles/story.css` | Overview chapters and the homepage MCP terminal demo |
| `src/assets/shots/` | Product captures used by the overview and tours |

The homepage MCP demo expands from its card to the viewport as visitors scroll and links the request, split-screen workspace, command, and result to scroll position. Visitors can also enter full-screen presentation mode, jump to a step, or inspect the example request and response. The right pane renders the workspace in HTML and CSS using the client's window and terminal styling. JavaScript moves the cursor and updates the character and output lines of the sample transcript. The completed transcript is available with reduced motion or JavaScript disabled.

The screenshots in `src/assets/shots` are drawn from the client's own pages with invented sample data; after an interface change, run `scripts/shots.sh` (needs the Flutter SDK) to replace them all.

The product and Cloud homepages share the platform links, workspace tour, screenshot viewer and MCP demo. Product colors live in `product.css` and `palette.css`. The product viewer softens green terminal highlights, while `cloud.css` keeps the hosted pages and previews warm. Original images remain available from the viewer. The build keeps the source PNGs in the repository, serves responsive WebP files, and links each picture to its highest-resolution variant. Keep any new screenshot's name and its localized captions in sync with `src/tour.ts`.
