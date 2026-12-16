// The legal collection (add-website D32): docs/legal/*.md, the canonical Privacy Policy and Terms
// of Service, read in place so the app can bundle the same files. The benchmarks collection
// (add-asr-benchmarks D12): docs/benchmarks/methodology.md, the prose of How Halo is measured.
import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';

export const collections = {
  legal: defineCollection({ loader: glob({ pattern: '*.md', base: '../docs/legal' }) }),
  benchmarks: defineCollection({ loader: glob({ pattern: 'methodology.md', base: '../docs/benchmarks' }) }),
};
