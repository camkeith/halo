// /benchmarks/results.json (add-asr-benchmarks D12): the results file the site is built from, with
// its exact bytes, so the raw file and the tables can never disagree.
import type { APIRoute } from 'astro';
import { resultsText } from '../../lib/benchmarks';

export const GET: APIRoute = () =>
  new Response(resultsText, { headers: { 'Content-Type': 'application/json; charset=utf-8' } });
