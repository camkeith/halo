// The legal collection (add-website D32): docs/legal/*.md, the canonical Privacy Policy and Terms
// of Service, read in place so the app can bundle the same files.
import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';

export const collections = {
  legal: defineCollection({ loader: glob({ pattern: '*.md', base: '../docs/legal' }) }),
};
