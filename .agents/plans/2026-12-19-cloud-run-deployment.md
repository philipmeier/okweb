# Implementation Plan: Cloud Run Containerization (`Dockerfile`, `nginx.conf`, `.dockerignore`) for `10zebra.dev` & `10zebra.com` Consolidation

**Date:** 2026-12-19  
**Status:** Completed

---

## 1. Goal & Summary of Review Findings

Prepare `10z-web` for containerized static deployment on **Google Cloud Run** where the marketing site (`10z-web`) and application (`10z`) are consolidated on the same domain—starting with the dev environment (**`10zebra.dev`**) and rolling out to production (**`10zebra.com`**).

Reviewing `astro.config.mjs`, internal links, `public/robots.txt`, and `src/pages/sitemap.xml.ts` surfaced four critical issues to fix alongside the 3 Cloud Run files:

1. **Dev Indexing Protection (`10zebra.dev` & `*.run.app` vs. `10zebra.com`):**
   - `10zebra.dev` and raw Cloud Run `*.run.app` URLs must **never** be indexed by search engines or AI crawlers.
   - Handling this at runtime in `nginx.conf` via `$http_x_forwarded_host` / `$host` lets the **exact same Docker image** safely serve `10zebra.dev` (`robots.txt` returns `User-agent: *\nDisallow: /` + `X-Robots-Tag: noindex, nofollow`) and `10zebra.com` / `www.10zebra.com` (serves the full SEO/AEO `public/robots.txt` with no `noindex` header).
2. **`astro.config.mjs` (Legacy GCS Bucket Settings):**
   - `site` currently defaults to `https://mid-10z-dev-1.storage.googleapis.com` instead of `https://10zebra.com` (with `SITE_URL` build-arg/env override for `https://10zebra.dev` if desired).
   - `gcsBucketIndexLinks()` unconditionally rewrites every link to `.../index.html` on every build. For Cloud Run + consolidated app routing, this must be opt-in (`GCS_INDEX_LINKS=true`, passed only by `scripts/deploy.mjs`).
3. **Hardcoded `/index.html` Internal Links (47 files, 208 occurrences in `src/`):**
   - Internal links across `src/` still point to `/index.html`, `/pricing/index.html`, `/login/index.html`, `/signup/index.html`, etc.
   - When consolidating with the app on `10zebra.dev` / `10zebra.com`, links like `/login` and `/signup` **must** be clean paths (not `/login/index.html`) so the router/Load Balancer/Firebase Hosting can cleanly dispatch auth/app routes to the app and marketing routes to `10z-web`, and so all marketing links match `<link rel="canonical">`, `sitemap.xml`, and `llms.txt`.
4. **`public/robots.txt` & `src/pages/sitemap.xml.ts` Bugs:**
   - `public/robots.txt` currently has `Disallow: /_astro/` (which blocks Googlebot from fetching compiled CSS, JS, and WebP assets needed to render pages) and places `Disallow: /_astro/` and `Disallow: /api/` under `User-agent: Cohere-ai` instead of `User-agent: *`.
   - `src/pages/sitemap.xml.ts` uses `post.slug`, which is `undefined` under Astro's `glob()` content loader (unlike `src/pages/blog/[slug].astro`, which uses `(post.slug || post.id || '').replace(/\.md$/, '')`), causing blog sitemap URLs to emit `/blog/undefined`.

---

## 2. Files to Be Created or Modified

| File | Action | Details |
| :--- | :--- | :--- |
| `Dockerfile` | **Create** | Multi-stage Docker build for Cloud Run: Stage 1 (`node:22-alpine`, matching `engines.node >= 22.12.0`) runs `npm ci` + `npm run build` with `ARG SITE_URL=https://10zebra.com`; Stage 2 (`nginx:1.27-alpine`) serves `/usr/share/nginx/html` on `${PORT}` (default `8080`) using `/etc/nginx/templates/default.conf.template` with `NGINX_ENVSUBST_FILTER=^PORT$` so Nginx variables (`$uri`, `$host`, etc.) are never altered. |
| `nginx.conf` | **Create** | Cloud Run Nginx config: resolves `$effective_host` (`X-Forwarded-Host` fallback `$host`), enforces `Disallow: /` on `/robots.txt` and `X-Robots-Tag: noindex, nofollow` for any host other than `10zebra.com` / `www.10zebra.com` (covering `10zebra.dev` and `*.run.app`), sets `absolute_redirect off;` and `port_in_redirect off;` (prevents `http://...:8080` leaks behind TLS), serves clean URLs via `try_files $uri $uri/index.html $uri/ =404;`, 301-redirects legacy `.../index.html` paths to clean URLs, enables gzip, sets immutable 1-year cache on `/_astro/`, revalidate cache on HTML/XML/TXT, security headers, and `/healthz`. |
| `.dockerignore` | **Create** | Excludes `.git/`, `node_modules/`, `dist/`, `.astro/`, `.agents/`, `docs/`, `scripts/`, `README.md`, `.env*`, `*.log`, editor/OS metadata, and Docker files while keeping `src/content/blog/*.md` and all Astro build inputs. |
| `astro.config.mjs` | **Modify** | Default `site` to `process.env.SITE_URL \|\| 'https://10zebra.com'` and gate `gcsBucketIndexLinks()` behind `process.env.GCS_INDEX_LINKS === 'true'`. |
| `scripts/deploy.mjs` | **Modify** | Pass `GCS_INDEX_LINKS: 'true'` during GCS static bucket builds so `deploy:dev` / `deploy:prod` remain compatible. |
| `public/robots.txt` | **Modify** | Remove `Disallow: /_astro/`, place `Disallow: /api/` (and `Disallow: /p/` for private user app workspaces if desired—keeping `Disallow: /api/` under `User-agent: *`), keep AI/AEO crawler `Allow: /` blocks, and keep `Sitemap: https://10zebra.com/sitemap.xml`. |
| `src/pages/sitemap.xml.ts` | **Modify** | Fix blog slug resolution from `post.slug` to `((post as any).slug \|\| post.id \|\| '').replace(/\.md$/, '')` so all blog entries resolve cleanly in `sitemap.xml`. |
| `src/**/*.astro` & `src/data/*.ts` (47 files) | **Modify** | Strip `/index.html` suffixes from internal links (`"/index.html"` &rarr; `"/"`, `"/login/index.html"` &rarr; `"/login"`, `"/signup/index.html"` &rarr; `"/signup"`, `"/pricing/index.html#rates"` &rarr; `"/pricing#rates"`, etc.). |
| `.agents/FILE_MAP.md` | **Modify** | Document `Dockerfile`, `nginx.conf`, and `.dockerignore` under Section 1 (`Root & Configuration Files`). |

> **Note for later consolidation:** `src/pages/demo.astro` currently embeds `https://10zebra.app/p/aTIc1jF5I6g7` (the live read-only demo board). Leaving it untouched for now so the demo continues loading until the app is live at `/p/...` on `10zebra.dev` / `10zebra.com`.

---

## 3. Cloud Run Host-Aware Routing Behavior (`nginx.conf`)

| Incoming Host (`X-Forwarded-Host` or `Host`) | `GET /robots.txt` | `X-Robots-Tag` Header | Clean URLs (`/pricing`, `/features/hybrid-production`) |
| :--- | :--- | :--- | :--- |
| **`10zebra.dev` / `www.10zebra.dev` / `*.run.app`** | `User-agent: *` / `Disallow: /` | `noindex, nofollow` | Served directly (HTTP 200, no `:8080` redirect) |
| **`10zebra.com` / `www.10zebra.com`** | Full `public/robots.txt` (`Allow: /` + AI crawlers + `Sitemap`) | *(omitted)* | Served directly (HTTP 200, no `:8080` redirect) |

---

## 4. Verification Steps

1. Confirm zero remaining hardcoded `/index.html` internal links across `src/` via `Select-String`.
2. Inspect `Dockerfile`, `nginx.conf`, `.dockerignore`, `astro.config.mjs`, `scripts/deploy.mjs`, `public/robots.txt`, and `src/pages/sitemap.xml.ts` for syntax and config correctness.
3. Verify `nginx.conf` uses `NGINX_ENVSUBST_FILTER=^PORT$` so only `${PORT}` is substituted at container startup and Nginx `$effective_host`, `$robots_tag`, `$uri`, and `$1` remain intact.
