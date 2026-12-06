// The Second brain graph (add-website D14, D31): the only source of its nodes, edges and validity.
// Days count from Sep 1 (day 0) to Dec 4 (day 94), the day of the story (D4). The month names
// date the demonstration (K14); the owner changes them here.

export type NodeType = 'person' | 'project' | 'decision' | 'meeting' | 'note' | 'action';

export interface GraphNode {
  id: string;
  label: string;
  type: NodeType;
  /** Position on the canvas, in percent. */
  x: number;
  y: number;
  /** First day the item exists, and the last day it is valid (omitted while still true). A
   * meeting is a moment: from and to are its day. */
  from: number;
  to?: number;
  /** Label side: below the node (default), or to its left or right. */
  side?: 'left' | 'right';
}

export interface GraphEdge {
  a: string;
  b: string;
  from: number;
  to?: number;
}

export const DAYS = 95;
export const TODAY = 94;

const MONTHS: Array<[string, number]> = [
  ['Sep', 0],
  ['Oct', 30],
  ['Nov', 61],
  ['Dec', 91],
];

/** "Nov 4" for a day number. */
export function dayLabel(day: number): string {
  let name = 'Sep';
  let start = 0;
  for (const [m, s] of MONTHS) if (day >= s) [name, start] = [m, s];
  return `${name} ${day - start + 1}`;
}

export const nodes: GraphNode[] = [
  { id: 'today', label: 'Today', type: 'note', x: 12, y: 10, from: 94 },
  { id: 'review', label: 'Pricing review', type: 'meeting', x: 40, y: 10, from: 94, to: 94 },
  { id: 'annual', label: 'Annual first', type: 'decision', x: 66, y: 6, from: 94 },
  { id: 'residency', label: 'Data-residency answer', type: 'action', x: 88, y: 19, from: 94, side: 'left' },
  { id: 'product', label: 'Product lead', type: 'person', x: 18, y: 36, from: 7 },
  { id: 'pricing', label: 'Pricing', type: 'project', x: 50, y: 33, from: 7 },
  { id: 'finance', label: 'Finance lead', type: 'person', x: 80, y: 37, from: 7 },
  { id: 'notes', label: 'Pricing notes', type: 'note', x: 60, y: 45, from: 72, side: 'left' },
  { id: 'monthly', label: 'Monthly first', type: 'decision', x: 36, y: 60, from: 7, to: 93 },
  { id: 'sync', label: 'Launch sync', type: 'meeting', x: 70, y: 64, from: 43, to: 43 },
  { id: 'legal', label: 'Legal', type: 'person', x: 88, y: 57, from: 21, to: 43, side: 'left' },
  { id: 'kickoff', label: 'Kickoff', type: 'meeting', x: 22, y: 86, from: 7, to: 7 },
  { id: 'launch', label: 'Launch', type: 'project', x: 62, y: 85, from: 7, to: 49 },
  // Field density for the instrument read: dim satellites outside the selected neighborhood.
  { id: 'ops', label: 'Ops', type: 'person', x: 8, y: 54, from: 14, side: 'right' },
  { id: 'board', label: 'Board packet', type: 'note', x: 32, y: 22, from: 80 },
  { id: 'eu', label: 'EU path', type: 'project', x: 92, y: 78, from: 28, to: 70, side: 'left' },
  { id: 'hiring', label: 'Hiring sync', type: 'meeting', x: 48, y: 78, from: 55, to: 55 },
];

/** The link typed in the Today note (drawn by the demonstration). */
export const NEW_EDGE: GraphEdge = { a: 'today', b: 'review', from: 94 };

export const edges: GraphEdge[] = [
  NEW_EDGE,
  { a: 'review', b: 'annual', from: 94 },
  { a: 'review', b: 'residency', from: 94 },
  { a: 'review', b: 'product', from: 94, to: 94 },
  { a: 'review', b: 'finance', from: 94, to: 94 },
  { a: 'review', b: 'pricing', from: 94, to: 94 },
  { a: 'pricing', b: 'monthly', from: 7, to: 93 },
  { a: 'pricing', b: 'notes', from: 72 },
  { a: 'notes', b: 'finance', from: 72 },
  { a: 'kickoff', b: 'monthly', from: 7, to: 7 },
  { a: 'kickoff', b: 'launch', from: 7, to: 7 },
  { a: 'product', b: 'launch', from: 7, to: 49 },
  { a: 'sync', b: 'legal', from: 43, to: 43 },
  { a: 'sync', b: 'launch', from: 43, to: 43 },
  { a: 'board', b: 'pricing', from: 80 },
  { a: 'ops', b: 'launch', from: 14, to: 49 },
  { a: 'eu', b: 'legal', from: 28, to: 43 },
  { a: 'hiring', b: 'product', from: 55, to: 55 },
];

/** The selected meeting once the link exists. */
export const SELECTED = 'review';

export type Mode = 'during' | 'asof';

/** During: the item overlaps the window. As of: the item had begun by the window's end and was
 * still valid then; a moment (a meeting, or a link made in one) stays once it happened. */
export function inWindow(item: { from: number; to?: number }, start: number, end: number, mode: Mode): boolean {
  if (mode === 'asof') return item.from <= end && (item.to === undefined || item.to === item.from || item.to >= end);
  return item.from <= end && (item.to ?? TODAY) >= start;
}
