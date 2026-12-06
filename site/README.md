# Atermius product site

The static site has an overview and seven guides in English and Simplified Chinese. English is the default language at [aterm-project.github.io/atermius](https://aterm-project.github.io/atermius/). Visitors can switch to the [Chinese overview](https://aterm-project.github.io/atermius/zh/) under `/zh/`. The guides cover connections, workspace, sync and deployment, file transfer, remote desktop, mobile use, and AI with MCP.

## Develop and build

Use Node.js 22.12 or later.

```bash
cd site
npm ci
npm run dev
npm run build
npm run preview
```

Open [http://localhost:4321/atermius/](http://localhost:4321/atermius/) or the [Chinese preview](http://localhost:4321/atermius/zh/). The development server rebuilds when files in `src/` and `public/` change. Refresh the browser to see edits. `npm run build` writes the static site to `dist/`. `SITE_URL` and `SITE_BASE` control canonical URLs and the deployment path, and `PORT` sets the local server port.

Set `HOST=0.0.0.0` to serve the preview on all IPv4 interfaces, or `HOST=::` for IPv6 and dual-stack access where supported. For example, run `HOST=:: PORT=4321 npm run preview` after building.

The build uses Astro's standalone compiler and render runtime for `.astro` templates, Feather for interface icons, esbuild for CSS and browser JavaScript, and Sharp for responsive screenshots. Swup handles transitions, metadata, in-page navigation and focus. GSAP ScrollTrigger drives the reading progress, the five-chapter overview, and the color transitions between sections. The site's motion respects the operating system's reduced-motion preference. The generated pages and links also work with JavaScript disabled.

`./deploy.sh` builds and publishes the static output to the existing GitHub Pages branch.

## Content and screenshots

| Path | Contents |
| --- | --- |
| `src/i18n.ts` | Bilingual navigation, overview, downloads, and accessibility labels |
| `src/tour.ts` | Tour routes, localized entries, screenshot IDs, and documentation links |
| `src/components/` | Shared shell, overview, tour layouts, icons, and screenshot frame |
| `src/styles/global.css` | Layout, type, color, active states, and responsive styles |
| `src/styles/story.css` | Overview chapters and the homepage MCP terminal demo |
| `src/assets/shots/` | Product captures used by the overview and tours |

The homepage MCP demo expands from its card to the viewport as visitors scroll and links the request, split-screen workspace, command, and result to scroll position. Visitors can also enter full-screen presentation mode, jump to a step, or inspect the example request and response. The right pane renders the workspace in HTML and CSS using the client's window and terminal styling. JavaScript moves the cursor and updates the character and output lines of the sample transcript. Command colors mirror the 24-entry palette in `apps/client/lib/mcp/mcp_activity.dart`. The completed transcript is available with reduced motion or JavaScript disabled.

Screenshots are captured from the working Atermius browser client. Host, vault, file and administrative captures use sample data in disposable instances. The mobile capture shows the web client at a phone viewport. The remote desktop setup capture shows the RDP host editor with a sample address.

The build keeps the source PNGs in the repository, serves responsive WebP files, and links each picture to its highest-resolution variant. Keep any new screenshot's name and its localized captions in sync with `src/tour.ts`.
