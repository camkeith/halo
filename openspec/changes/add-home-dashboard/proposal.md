# add-home-dashboard

## Why

The owner asked on 2026-12-07 for Home to be a dashboard. Home is a timeline of everything: it does not say what is on now, what needs the person, what is due or how the day is going.

## What Changes

- Home gains a view, **Overview**, and opens on it. One column: the dictation key with this week's count, **Now**, **Needs attention**, **Due**, **Since yesterday** (mornings) and **Today so far**. A part with nothing to say is not drawn.
- Timeline and List stay, one click away. ⌥⌘0 shows Overview; the other chords do not move.
- The Home header and the Teach Halo offer move from the Timeline to Overview.
- The status menu and Home read one list of problems.
- Home's calendar line is read while Overview shows; the Privacy Policy says so.

## Capabilities

### New Capabilities

- `home-overview`: the Overview view of Home.

### Modified Capabilities

- `library-navigation`: Home's modes and their chords, the Home header and the empty Home.
- `library-timeline-rail`: the rail no longer draws the Home header.

## Impact

`HaloUI` (state and view), the App (owner view, calendar visibility, attention list, a one-time mode reset), the Privacy Policy and the Terms. No migration, no new dependency, no model, no network.

## Out of Scope

- Tiles, streaks, words per minute and "time saved" (cut).
- Insights and meeting talk figures (later slices of the home-dashboard plan).
- What Halo changed and learned words with Undo, Working rows, later events, a Record control.
- Organize work and always-on listening, which have a seam here and no lines.
