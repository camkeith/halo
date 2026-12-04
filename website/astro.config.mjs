// Halo website: a static Astro build with React islands (add-website D29, D34, D35).
import { readFileSync } from 'node:fs';
import { defineConfig, passthroughImageService } from 'astro/config';
import { unified } from '@astrojs/markdown-remark';
import react from '@astrojs/react';

// The site origin with a trailing slash, set in one place (the Makefile, or the deploy script).
const site = process.env.SITE_URL;
if (!site) {
  throw new Error('SITE_URL is not set; run through make (make site-build), which sets it');
}

// The production Content-Security-Policy, sent by `astro preview` only (D35).
const csp = readFileSync(new URL('../infra/website/content-security-policy.txt', import.meta.url), 'utf8').trim();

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
  },
  integrations: [react()],
  markdown: {
    processor: unified({ smartypants: false }),
  },
  image: { service: passthroughImageService() },
  devToolbar: { enabled: false },
  server: ({ command }) => (command === 'preview' ? { headers: { 'Content-Security-Policy': csp } } : {}),
});
