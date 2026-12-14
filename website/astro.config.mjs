// Halo website: a static Astro build with React islands (add-website D29, D34, D35).
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig, passthroughImageService } from 'astro/config';
import { unified } from '@astrojs/markdown-remark';
import react from '@astrojs/react';
import { legalMarkdown } from './src/lib/legal-markdown.ts';
import { rehypeExternalLinks } from './src/lib/links.ts';

// The site origin with a trailing slash, set in one place (the Makefile, or the deploy script).
const site = process.env.SITE_URL;
if (!site) {
  throw new Error('SITE_URL is not set; run through make (make site-build), which sets it');
}

// The production Content-Security-Policy, sent by `astro preview` only (D35).
const csp = readFileSync(new URL('../infra/website/content-security-policy.txt', import.meta.url), 'utf8').trim();

// The benchmark results the site shows (add-asr-benchmarks D12): docs/benchmarks/results.json, or
// the file named by HALO_BENCH_RESULTS (relative to the repository) to review the optional rows.
// make site-check and make site-deploy never set it; site-check fails a build made from another file.
const repositoryRoot = fileURLToPath(new URL('..', import.meta.url));
const benchResults = resolve(repositoryRoot, process.env.HALO_BENCH_RESULTS || 'docs/benchmarks/results.json');

export default defineConfig({
  output: 'static',
  site,
  base: '/',
  trailingSlash: 'always',
  build: {
    format: 'directory',
    inlineStylesheets: 'never',
  },
  vite: {
    build: { assetsInlineLimit: 0 },
    resolve: { alias: [{ find: /^halo:bench-results/, replacement: benchResults }] },
  },
  integrations: [react()],
  markdown: {
    // SmartyPants off so the page text matches the Markdown; the legal subset guard (D32); off-site
    // links open in a new tab (D44).
    processor: unified({
      remarkPlugins: [legalMarkdown],
      rehypePlugins: [[rehypeExternalLinks, { site }]],
      smartypants: false,
    }),
  },
  image: { service: passthroughImageService() },
  devToolbar: { enabled: false },
  server: ({ command }) => (command === 'preview' ? { headers: { 'Content-Security-Policy': csp } } : {}),
});
