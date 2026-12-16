---
title: Obsidian feature sample
status: draft
priority: 3
done: false
due: 2026-12-10
updated: 2026-12-07T14:02
tags: [project/halo, "review"]
aliases:
  - Feature sample
  - Sample note
owner: "[[Cameron]]"
related:
  - "[[Q1 planning]]"
  - "[[Roadmap#Later]]"
defaults: &defaults
  color: graphite
summary: |
  A multi-line scalar
  that Halo keeps as written.
cssclasses: wide
---

# Obsidian feature sample

This note links to [[Q1 planning]], to a heading in [[Q1 planning#Budget]],
to a block in [[Q1 planning#^b7k2xq]], and with display text to
[[Q1 planning#Budget|the budget]]. A same-note link: [[#Tasks]].

An alias-style link [[Roadmap|the roadmap]] and an image embed:

![[Pasted image 20261207140209.png]]

A note embed and a block embed:

![[Weekly review]]

![[Q1 planning#^b7k2xq]]

Nested tags: #project/halo, #project/halo/editor and #review-2026.
Not tags: #2026, issue #, and a url https://example.com/#anchor.

This sentence is ==highlighted== in the middle. ^p1abcd

## Callouts

> [!note] A note callout
> With a body line.

> [!tip]
> A tip with no title.

> [!warning]- Folded warning
> Careful here.

> [!danger] Danger
> Do not do this.

> [!quote] A quote
> Someone said this.

## Footnotes

Halo reads footnotes[^1] and named ones[^source].

[^1]: The first footnote.
    It continues on an indented line.

[^source]: A named footnote with a [[Q1 planning|link]] and `code`.

## Table

| Task | Owner | Due |
| --- | --- | --- |
| Draft | [[Cameron]] | 2026-12-10 |
| Review | #review | 2026-12-11 |

^table1

## Tasks

- [ ] Write the draft #writing
- [x] Book the room ^task01
  - [ ] Nested follow-up
- Plain item

## HTML

<details>
<summary>Raw HTML stays text</summary>
Halo never renders it, so [[Hidden link]] here is text.
</details>

Last line with an emoji 🎉 and a tag #done.
