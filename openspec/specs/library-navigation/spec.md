# Spec Delta: library-navigation

## Purpose

The main window's information architecture: which sections exist and when they appear, how the keyboard reaches them, how a collection is viewed (Timeline, List, Calendar) through the shared Lens, how an item opens and who may supply its view, the load and empty states, keyboard and VoiceOver access, the command palette and quick switcher, the shortcut collision check, and the whole-window chrome and snapshots.

## Requirements

### Requirement: Section registry and visibility

The sidebar SHALL list sections in this fixed order: Home, Ask, Notes, Meetings, Dictations, People, Graph, Action items, Inbox; then a Library group with Folders, Tags and Trash; then Sources. A section SHALL be drawn only when the registry marks it shipped. The shipping registry for this change SHALL contain exactly Home and Dictations. There SHALL be no Timeline section.

#### Scenario: Shipping sidebar
- **WHEN** the main window is built with the shipping registry
- **THEN** the sidebar shows Home and Dictations, in that order, and no Ask, Notes, Meetings, People, Graph, Action items, Inbox, Library or Sources row

#### Scenario: Fixture registry with notes
- **WHEN** the window is built with a registry containing Home, Notes, Dictations, Folders, Tags and Trash
- **THEN** the sidebar shows Home, Notes, Dictations, then a Library group with Folders, Tags and Trash

### Requirement: Visible kinds

Home, search, the palette and the switcher SHALL show only items whose kind belongs to a visible section. Home SHALL be hidden when no item kind is visible.

#### Scenario: Hidden kind does not leak
- **WHEN** the store holds a note and the shipping registry is used
- **THEN** Home, search results, palette results and the switcher contain no note

#### Scenario: No visible kind
- **WHEN** the registry contains Home and no section with an item kind
- **THEN** the sidebar shows no Home row

### Requirement: Controls follow the registry

A control that cannot act on any visible kind SHALL be omitted rather than shown disabled. Disabled controls SHALL be used only for transient states.

#### Scenario: Shipping build controls
- **WHEN** the window is built with the shipping registry
- **THEN** there is no Organize menu, no Move to Folder, Tags or Move to Trash entry in any context menu, no Folder or Tags column in List, no Lens tag control, and no Home kinds menu

#### Scenario: Search Everything only when wider
- **WHEN** a search in Dictations returns nothing with the shipping registry
- **THEN** no Search Everything action is shown, because Home covers the same kinds

### Requirement: Section shortcuts by position

Command-1 to Command-9 SHALL select the visible primary sections by their position in the fixed order. Library and Sources rows SHALL have no digit. Each shortcut SHALL appear in the View menu and in the row's help tag, and never as text inside the row.

#### Scenario: Shipping digits
- **WHEN** the View menu is built with the shipping registry
- **THEN** Command-1 selects Home, Command-2 selects Dictations, and Command-3 to Command-9 are not bound

#### Scenario: All sections shipped
- **WHEN** the registry contains all nine primary sections
- **THEN** Command-1 is Home and Command-9 is Inbox, in the synthesis 5.5 order

#### Scenario: Window closed
- **WHEN** the main window is closed and the user chooses Home from the View menu
- **THEN** the main window opens with Home selected

### Requirement: Sidebar footer

The sidebar SHALL end with a footer row showing the installed dictation model's display name in Martian Mono and the line "On this Mac". The installed-model row SHALL show a neutral fill while the pointer is over its clickable width. Activating the footer SHALL open Settings on the Models pane. With no speech model installed, the footer SHALL be a visible button reading "Get a speech model" that opens the same pane.

#### Scenario: Model installed
- **WHEN** Parakeet Ultra is installed
- **THEN** the footer shows "Parakeet Ultra" and "On this Mac", and activating it opens Settings on Models

#### Scenario: Hover and open the installed model
- **WHEN** the owner moves over the installed-model row, moves away, then clicks the row once
- **THEN** the hover fill appears and clears without changing the selected Library section, and the click opens Models settings once

#### Scenario: No model
- **WHEN** no speech model is installed
- **THEN** the footer is a button reading "Get a speech model" and activating it opens Settings on Models

### Requirement: Library load states

The library SHALL distinguish loading, ready and unavailable on the roots it draws. While loading it SHALL draw nothing for 300 ms and skeleton rows after that. When the store cannot be opened or read, it SHALL show "Couldn't open your library", the sentence "Your dictations are still on this Mac." (naming the visible kinds), and one action, Try Again, which re-opens the store and reloads. The library-empty copy SHALL be shown only after a load that succeeded with no items.

#### Scenario: Store error
- **WHEN** the store open or a list read fails with a storage error and Home is selected
- **THEN** the window shows "Couldn't open your library" with Try Again, and never "No dictations yet"

### Requirement: Owned section states

A section whose root the App supplies (an owned section, such as Dictations with add-dictation-history) SHALL show its owner's loading, locked and empty states instead of the library's. The library's own Dictations copy SHALL be used only when no owner supplies the Dictations root.

#### Scenario: Store error on an owned section
- **WHEN** the store open fails and the owned Dictations section is selected
- **THEN** the window shows add-dictation-history's locked state ("Couldn't open your library" with Try Again, which opens the store as Home's Try Again does; "Your Mac is out of space" when its disk is nearly full), not the library's copy

#### Scenario: Owned Dictations empty
- **WHEN** Dictations is owned by add-dictation-history, the dictation key is Right Option and there are no dictations
- **THEN** the window shows history's "No dictations yet" with a sentence naming Right Option and Open Privacy Settings

#### Scenario: Try Again
- **WHEN** Try Again is chosen and the store now opens
- **THEN** the library loads and shows its rows

### Requirement: Empty states

Empty-state copy SHALL name only visible kinds. When dictations are the only visible kind, Home SHALL say how to dictate, as Dictations does, naming the configured dictation key. Home SHALL offer one action, "Dictation Settings…", which opens Settings on the Dictation tab. The toolbar subtitle SHALL be empty over an empty collection. Owned sections follow "Owned section states".

#### Scenario: Shipping Home empty
- **WHEN** Home is empty with the shipping registry and the dictation key is Fn
- **THEN** the title reads "No dictations yet", the sentence reads "Hold Fn in any app and speak.", it mentions neither meetings nor notes, and the subtitle is empty

### Requirement: Home header

Home's Timeline SHALL begin, when it lists dictations and the Lens sets no range or tag, with a header that shows the dictation key as a keycap with "Hold to dictate in any app", and on the right this calendar week's dictation count and total length spoken in Martian Mono over "This week".

#### Scenario: Header this week
- **WHEN** Home shows two dictations from this week, of 12 and 50 seconds, and one from two weeks ago, with the key Fn
- **THEN** the header shows the Fn keycap and "2 dictations · 1:02" over "This week"

### Requirement: Detail navigation stack

The detail column SHALL be a navigation stack whose root is the selected section's full-width collection. A plain primary click or Return on an openable item SHALL push its detail. An unselected openable row SHALL show a neutral hover fill. Back SHALL restore selection and scroll position, and SHALL be disabled at the root.

#### Scenario: Open a dictation with one click
- **WHEN** the owner hovers over a dictation in Timeline, List or search results and clicks its row once
- **THEN** the row shows a hover fill and the click opens the dictation detail

#### Scenario: Secondary row interactions
- **WHEN** the owner clicks Copy, drags a row, opens its context menu or selects with a modifier held
- **THEN** the requested action runs without opening a detail

#### Scenario: Push and back
- **WHEN** an item is opened and View › Back is chosen with Command-[
- **THEN** the collection shows again at full width with the same item selected

#### Scenario: Back at the root
- **WHEN** no item is pushed
- **THEN** the Back menu item is disabled

### Requirement: Owner views

The window SHALL ask the App for a view by reference, either an item (kind and id) or a section root. A view returned for an item SHALL replace the built-in item view. A view returned for a section root SHALL be the section's Timeline, under the window's view-mode picker and Lens bar; List SHALL draw the library's table of the section's items. The toolbar search field SHALL stay, and while a query is active the library's search results SHALL replace the root, as in every section.

#### Scenario: Owner item view wins
- **WHEN** the App returns its own view for a dictation item
- **THEN** that view is shown instead of the read-only item view

#### Scenario: Owner section root
- **WHEN** the App returns a view for the Dictations section root
- **THEN** it is the Timeline under the picker (Timeline, List) and the Lens bar, choosing List shows the library's table of dictations, and typing in the toolbar search field shows the library's results for Dictations in place of that root

### Requirement: Owned sections

On a section whose root the App supplies, the picker, the View menu and the palette SHALL offer the section's modes (Dictations: Timeline and List), the owner's root SHALL list only the rows inside the Lens range, and the section's count SHALL be the number of rows the owner shows, as the owner reports them. Items SHALL open over their owner's root except for search results and dictations opened from Home Timeline or List. Those rows SHALL open over the current section.

#### Scenario: Dictation opened from Home
- **WHEN** a dictation row in the Home Timeline or List is opened
- **THEN** its detail is pushed over Home, and Back returns to the same Home row and scroll position

#### Scenario: Dictation opened from Home search
- **WHEN** a dictation row in Home search is opened and Back is chosen
- **THEN** Home keeps the same search query, selected result and scroll position

#### Scenario: Range set on Home
- **WHEN** the Lens range is today on Home and the user selects the owned Dictations section
- **THEN** the Dictations list shows only today's dictations under the Lens bar, the subtitle counts those rows, and View › as Timeline and as List are enabled

### Requirement: Read-only dictation view

When the App returns no item view for a dictation, the window SHALL show a read-only view with the preview as title, a metadata line (kind, date and time), the saved text resolved by the same rule as Copy in the human reading style inside the 680 pt measure, leading-aligned and selectable, and a Copy button. Notes and meetings SHALL have no built-in item view.

#### Scenario: Open a dictation
- **WHEN** a dictation is selected in Timeline and Return is pressed
- **THEN** the detail shows that dictation's saved text using the same precedence as Copy, and the toolbar shows a back button

### Requirement: Dictation previews

A dictation row SHALL be titled with the first line of its saved text using the same precedence as Copy, trimmed and cut to 120 characters, in Timeline, List, Calendar cells, search results and the item view. The library row query SHALL still select no transcript text. Previews SHALL be read separately for the rows shown.

#### Scenario: Distinct rows
- **WHEN** two dictations with different text are shown on Home
- **THEN** their rows have different titles, each the start of its own text

### Requirement: Copy dictations

Edit › Copy (Command-C) and a context-menu Copy on one or more selected dictation rows SHALL copy their available text in row order, joined by one blank line, to the general pasteboard as a normal copy. The successfully copied rows SHALL confirm by motion without a toast. VoiceOver SHALL hear "Copied" (or "Copied <n> dictations") after the pasteboard accepts the write.

#### Scenario: Copy two rows
- **WHEN** two dictation rows with available text are selected in Timeline and Command-C is pressed
- **THEN** the pasteboard holds both texts in row order separated by a blank line, and VoiceOver hears "Copied 2 dictations"

#### Scenario: Pasteboard refusal
- **WHEN** the pasteboard refuses a requested row or detail copy
- **THEN** Halo does not show or announce a new copy confirmation

#### Scenario: Selection changes before Copy runs
- **WHEN** the row selection changes after the Copy command becomes available
- **THEN** the command copies only the current selection's available dictation text in its current row order

### Requirement: View modes per section

Each section SHALL offer only the view modes that apply to it: Home offers Timeline, List and Calendar; Notes and Dictations offer Timeline and List; a folder, a tag and Trash offer List. The toolbar picker SHALL be hidden when a section has one mode. Board and Graph SHALL NOT appear in the picker or the View menu in this change.

#### Scenario: Home modes
- **WHEN** Home is selected
- **THEN** the picker shows Timeline, List and Calendar and no Board or Graph

### Requirement: View mode chords and memory

Option-Command-1 to Option-Command-3 SHALL select Timeline, List and Calendar. The last mode SHALL be remembered per section. The default SHALL be Timeline where it applies, otherwise List.

#### Scenario: Remembered mode
- **WHEN** Home is switched to Calendar, the user goes to Notes in a fixture registry and back to Home
- **THEN** Home shows Calendar and Notes shows its own last mode

#### Scenario: Not applicable
- **WHEN** Notes is selected in a fixture registry
- **THEN** the picker shows Timeline and List, and the View menu item "as Calendar" is disabled

#### Scenario: Owned section has its modes
- **WHEN** the owned Dictations section is selected
- **THEN** the picker shows Timeline and List by name, and View › as Calendar is disabled

#### Scenario: Single mode
- **WHEN** Trash is selected in a fixture registry
- **THEN** no view-mode picker is shown

### Requirement: Timeline day ledger

Timeline SHALL group items by local calendar day, newest first.

#### Scenario: Daylight-saving day
- **WHEN** items are created at 00:30 and 23:30 local time on 2026-11-01 in America/New_York
- **THEN** both items are under the same day header

### Requirement: Timeline rows

Day headers SHALL read "Today", "Yesterday" or the weekday, with the short date in Martian Mono on the trailing edge. Rows SHALL show the start time in Martian Mono in a leading gutter, in the Mac's hour cycle (template `jmm`), the title, a caption line, and the right-hand column of "One ledger for dictations". While a query is active the second line SHALL be the search excerpt. Rows SHALL be separated by rules and SHALL NOT be drawn as cards. Timeline SHALL contain no gold.

#### Scenario: Search rows carry the excerpt
- **WHEN** the query is `pricing` in Home Timeline with Notes visible
- **THEN** each note hit's second line is its excerpt with "pricing" marked, and each dictation hit shows its marked excerpt as its one line

### Requirement: Timeline row facts

A row's caption SHALL hold the kind only when the section shows more than one kind, a note's folder, and a dictation's app, and SHALL be absent when there is nothing to say; a dictation's length and marker or fineness SHALL be the right-hand column. A dictation's title is its first line, so a dictation search hit SHALL show its marked excerpt as its only line. On the focused graphite selection, row text SHALL turn `onGraphite`.

#### Scenario: One kind shows no kind line
- **WHEN** Home shows only dictations
- **THEN** no row's caption reads "Dictation"; a dictation spoken into Mail for 12 seconds reads "Mail" with "0:12" on the right

### Requirement: One ledger for dictations

Home, folders, tags, the search results and the owned Dictations list SHALL draw rows and day headers with one grammar: the time in a Martian Mono gutter, the title on one line over the caption (the kind when kinds are mixed, a note's folder, a dictation's app), and a right-aligned column with a dictation's length in Martian Mono over its marker with the status glyph, or its fineness when no marker applies and fineness is shown.

#### Scenario: Same row in Home and Dictations
- **WHEN** a recovered dictation spoken into Safari for 7 seconds is shown in Home Timeline and in the Dictations list
- **THEN** both rows show its time in the gutter, "Safari" under the title, and "0:07" over the info glyph and "Recovered" on the right

### Requirement: Ledger day headers and shared facts

Day headers SHALL read "Today", "Yesterday" or the weekday on the leading edge and the short date ("Fri, Dec 4", with the year only when it is not this year) in Martian Mono on the trailing edge. A day whose local calendar interval ends at the start of Today SHALL read "Yesterday", including when a daylight-saving transition skips local midnight. A dictation's facts SHALL be built by one rule for every list, so the same dictation reads the same in each.

#### Scenario: Fineness on Home
- **WHEN** a dictation the cleanup changed (96% your words) is shown in Home Timeline and in the Dictations list with fineness shown
- **THEN** both rows show "96% your words" under its length on the right

#### Scenario: Yesterday at a skipped midnight
- **WHEN** a user in America/Sao_Paulo views the Timeline at noon on November 4, 2018
- **THEN** November 4 reads "Today", November 3 reads "Yesterday", and November 2 reads "Friday"

### Requirement: Row Copy and Command-F

Copyable rows SHALL show the Copy icon at the trailing edge on hover or focused selection and expose Copy to VoiceOver. Dictation detail SHALL use the same icon. The icon SHALL cross-fade to a checkmark for two seconds from that dictation's latest successful copy while retaining the row's time. Command-F in collections, search results and the Dictations list SHALL focus toolbar search. Item views SHALL leave Command-F to Find in Note (add-notes-editor).

#### Scenario: Copy on hover
- **WHEN** the pointer rests on a dictation row in Home and Copy is clicked
- **THEN** the dictation's text is on the pasteboard, the trailing copy icon shows a checkmark for two seconds, and the row's time stays visible

#### Scenario: Copy different rows in quick succession
- **WHEN** the user successfully copies a dictation row and copies another row one second later
- **THEN** the first row's checkmark remains visible for the rest of its own two-second interval
- **AND** the second row's checkmark remains visible for two seconds from the second copy

#### Scenario: Copy existing text while retrying transcription
- **WHEN** a row's existing text is successfully copied during a retry
- **THEN** its trailing slot shows the checkmark for the confirmation interval and resumes the Writing motion if the retry is still running

#### Scenario: Copy repeatedly in dictation detail
- **WHEN** the user copies the displayed dictation twice before the first confirmation expires
- **THEN** the detail icon holds the checkmark for two seconds from the second success and then returns to Copy

#### Scenario: Command-F on Home
- **WHEN** Home Timeline has focus and Command-F is pressed
- **THEN** the toolbar search field is the first responder

### Requirement: Shared Lens

The Lens SHALL be one window-wide value of range, tags and query. Its range and tags SHALL filter Timeline, List, Calendar and search results in every section. Kinds SHALL be chosen per section, and Home SHALL offer "All kinds" as its default when two or more kinds are visible. The range menu SHALL offer All time, Today, This week, This month and Custom…; Custom… SHALL open a popover with From and To dates, an inline error when To is before From, and Cancel and Apply.

#### Scenario: Shared range
- **WHEN** the Lens range is set to This week in Timeline and the mode is switched to Calendar
- **THEN** Calendar shows that week and the Lens range is unchanged

#### Scenario: Range in List
- **WHEN** the Lens range is Today and the mode is switched to List
- **THEN** List shows only today's items and the Lens bar shows the range

#### Scenario: Range over search results
- **WHEN** the Lens range is Today and a query has results
- **THEN** the Lens bar with the range and Clear stays above the results, and the subtitle counts the results ("2 results"), not the collection

#### Scenario: Kinds per section
- **WHEN** Home's kinds are set to dictations only in a fixture registry with notes, and the user goes to another section and back
- **THEN** Home still shows dictations only, and the other section's kinds were not changed

#### Scenario: Tag in the Lens
- **WHEN** the Lens holds the tag `project`
- **THEN** Timeline shows only notes tagged `project` or a descendant such as `project/halo`

#### Scenario: Filtered empty
- **WHEN** the library has items and the Lens range is a day with none
- **THEN** the collection shows "Nothing in this range", a sentence naming the day, and one action Show All Time, and not the library-empty copy

#### Scenario: Custom range error
- **WHEN** Custom… is opened and To is set before From
- **THEN** the popover shows "The end date is before the start date." and Apply is disabled

### Requirement: List mode

List SHALL be a sortable table with the columns Title and Created; Kind only when the section shows more than one kind; Details (a dictation's app, length and marker) when it shows dictations; plus Folder and Tags when Notes is visible, sortable by Title and Created, with multiple selection. When Notes is visible, note actions (Move to Folder, Tags, Move to Trash) SHALL be disabled for a selection that holds no note.

#### Scenario: Sort by created
- **WHEN** the Created column is sorted ascending
- **THEN** the oldest item is first

#### Scenario: Dictation selection
- **WHEN** Notes is visible and only dictations are selected
- **THEN** Move to Folder, Tags and Move to Trash are disabled and Copy is enabled

### Requirement: List fits the window

Every List column SHALL fit the default 1050 pt window, and the rows SHALL sit on `ground` with no alternating stripes, so the table runs under the floating sidebar as Timeline does.

#### Scenario: Home List with Notes
- **WHEN** Home List shows notes and dictations with Folder and Tags in the default window
- **THEN** every column header is in view, long cells end in an ellipsis, and no row stripe starts at the sidebar's edge

### Requirement: Calendar Week and Month

Calendar SHALL show the Lens range as a week of seven columns or a month of six rows of seven days, starting on the calendar's first weekday, with Today, Previous and Next controls. A month day cell SHALL list at most three item titles and then "+N more". Choosing "+N more" or a day number SHALL switch to Timeline with the Lens range set to that day. Navigating SHALL set the Lens range to the visible period.

#### Scenario: Month grid shape
- **WHEN** December 2026 is shown with Sunday as the first weekday
- **THEN** the grid has 42 days starting Sunday 2026-11-29

#### Scenario: Monday start
- **WHEN** the calendar's first weekday is Monday and the week containing 2026-12-06 is shown
- **THEN** the columns run from Monday 2026-11-30 to Sunday 2026-12-06

#### Scenario: Overflow
- **WHEN** a day holds five items in Month
- **THEN** the cell lists three and "+2 more", and choosing it shows Timeline with the Lens range set to that day

### Requirement: Calendar fills the column

The month rows and the week columns SHALL fill the column's height, scrolling only when the window is too short. The six month rows SHALL keep one height; a cell SHALL list as many of its titles as the row holds and fold the rest into "+N more". A month cell SHALL show item titles without times, which the tooltip, the week columns and the day carry.

#### Scenario: Week columns reach the bottom
- **WHEN** a week is shown in a window taller than its items
- **THEN** each day column and its rule run to the bottom of the column, less the 20 pt content inset

#### Scenario: Month grid is closed
- **WHEN** a month is shown in a window taller than six rows of three items
- **THEN** the six rows fill the column and a rule closes the last row at the bottom, less the 20 pt content inset

### Requirement: Calendar keyboard

Calendar day cells SHALL be focusable; arrow keys SHALL move the focused day and Return SHALL open it in Timeline. Command-Left and Command-Right SHALL NOT be bound in this change; the palette SHALL offer Previous Period, Next Period and Today.

#### Scenario: Arrow keys
- **WHEN** Thursday 2026-12-31 is focused in Month and Right Arrow is pressed
- **THEN** Friday 2027-01-01 is focused and the Lens range is January 2027

### Requirement: Keyboard and VoiceOver

Each Timeline and List row SHALL be one accessibility element labeled with its time, title or preview, and kind. Each Calendar day cell SHALL be one element labeled with its date and item count. Search excerpt matches SHALL carry an accessibility attribute so VoiceOver can announce them. Every collection action SHALL be reachable from the keyboard.

#### Scenario: Row label
- **WHEN** VoiceOver reads a dictation row made at 15:42 with the preview "Send the pricing deck"
- **THEN** it reads one element "3:42 PM, Send the pricing deck, dictation" in an en_US 12-hour locale, and "15:42, Send the pricing deck, dictation" in en_GB

#### Scenario: Day cell label
- **WHEN** VoiceOver reads the cell for Friday, December 4 holding three dictations, under en_US
- **THEN** it reads one element "Friday, December 4, 3 dictations"

### Requirement: Command palette contents

Command-K SHALL open an overlay that lists the commands available now (go to each visible section, the applicable view modes, Search Library, the Calendar period commands in Calendar, Open Settings, Halo Diagnostics, and Show Trash and New Folder when Notes is visible), then item titles of visible kinds other than dictations, then "Search for '<text>'".

#### Scenario: Run a command
- **WHEN** the palette is open, "dict" is typed and Return is pressed
- **THEN** the Dictations section is selected and the palette is closed

#### Scenario: No unavailable command
- **WHEN** the palette is opened with the shipping registry
- **THEN** it lists no Ask, Notes, Meetings, Board, Graph, Show Trash or New Folder command

### Requirement: Palette prompt

The palette field's prompt SHALL read "Type a command or a title" only when a titled kind (notes or meetings) is visible, and "Type a command or search" otherwise.

#### Scenario: Shipping prompt
- **WHEN** the palette is opened with the shipping registry
- **THEN** its prompt reads "Type a command or search"

#### Scenario: Search hand-off
- **WHEN** "pricing" is typed and the last row is chosen
- **THEN** the toolbar search field holds "pricing" and the results are shown

### Requirement: Transcript commands in the palette

The palette SHALL list Copy Last Transcript only while a last transcript exists, with a hint showing the user's recorded chord, and SHALL NOT list Paste Last Transcript.

#### Scenario: No last transcript
- **WHEN** no last transcript is stored and the palette is opened
- **THEN** it lists no Copy Last Transcript command

### Requirement: Overlay behavior

In the overlay, Up and Down SHALL move, Return SHALL run, and Escape SHALL close and return focus, while the overlay's text field has focus. The overlay SHALL use an opaque surface fill, the popover radius and shadow, and no glass. Under Reduce Motion it SHALL appear and disappear as an opacity change only.

Palette and Quick Switcher SHALL highlight an unselected row under the pointer with the neutral selection fill at 60 percent opacity.

#### Scenario: Arrow keys in the field
- **WHEN** the overlay's field has focus and Down Arrow is pressed twice
- **THEN** the third row is selected

#### Scenario: Escape
- **WHEN** the overlay is open and Escape is pressed
- **THEN** it closes and focus returns to the view that had it

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the palette opens
- **THEN** it fades in over 120 ms with no movement

#### Scenario: Hover and leave row padding
- **GIVEN** either overlay mode in light or dark appearance with the text field focused and a different row selected
- **WHEN** the pointer enters an unselected row's padding and then leaves the row
- **THEN** the neutral hover fill appears and clears, while the keyboard-selected row retains its full fill and VoiceOver selected trait, the field retains focus and the scroll position stays in place

#### Scenario: Return while hovering another result
- **WHEN** the pointer rests over one result and Return is pressed with another result selected
- **THEN** the overlay runs the keyboard-selected result once

#### Scenario: Click row padding
- **WHEN** the user clicks the padding of a result with another result selected
- **THEN** the overlay runs the clicked result once

### Requirement: Quick switcher

When Notes is visible, Command-O SHALL open the overlay in switcher mode, listing notes, folders and tags ranked by the title matcher, and Return SHALL open the chosen one. With the shipping registry, there SHALL be no Open Quickly menu item and Command-O SHALL be unbound.

#### Scenario: Shipping build
- **WHEN** the main menu is built with the shipping registry
- **THEN** no item has the key equivalent Command-O

#### Scenario: Ranking
- **WHEN** the titles are "Q1 planning", "Quarterly plan" and "Plan" and the query is "plan"
- **THEN** the order is "Plan", "Q1 planning", "Quarterly plan"

### Requirement: Move to Trash and text editing

When Notes is visible, the Move to Trash menu item (Command-Delete) SHALL be disabled while a text field or text view in the key window is first responder or the overlay is open, so Command-Delete edits the text.

#### Scenario: Search field focused
- **WHEN** a note is selected and the toolbar search field is being edited
- **THEN** Move to Trash is disabled and the selected note stays out of Trash after Command-Delete

### Requirement: Shortcut collision check

A single shortcut table SHALL list every in-app chord and every Halo global hotkey default with its status (bound, reserved, system, global) and owner, including the reserved chords of later changes. A test SHALL fail when two menu items share a chord, when a reserved or global chord is bound by any menu item, or when a bound menu chord in the table has no menu item.

#### Scenario: Reserved rows
- **WHEN** the shortcut table is read
- **THEN** Control-Command-G, Command-Left, Command-Right, Command-Plus and Command-Minus are reserved for add-time-views, Option-Command-4 and Option-Command-5 are reserved, and the synthesis 5.5 chords of later changes are reserved with their owners

#### Scenario: Reserved chord bound
- **WHEN** a menu item is given Control-Command-G
- **THEN** the collision test fails, naming the chord and its owner add-time-views

#### Scenario: Global rows
- **WHEN** the shortcut table is compared with HaloPlatform's dictation defaults
- **THEN** its global rows are Control-Shift-Space, Control-Command-V and Control-Command-C for add-dictation and Option-Command-R for add-meeting-capture, equal to those defaults

#### Scenario: Global chord bound
- **WHEN** a menu item is given Control-Command-V
- **THEN** the collision test fails, naming Paste Last Transcript

#### Scenario: Clean build
- **WHEN** the collision test runs on the shipping menu and on the fixture menu with Notes
- **THEN** it passes

### Requirement: Recorded dictation shortcuts

Recording a dictation shortcut equal to a bound or reserved in-app chord SHALL be refused with "Halo uses this shortcut for <meaning>."

#### Scenario: Recording an in-app chord
- **WHEN** the user records Command-K for Toggle dictation
- **THEN** the recorder refuses it with "Halo uses this shortcut for Command Palette."

### Requirement: Window chrome and snapshots

Every new column view SHALL own one scroll view that fills the column, SHALL paint `ground` under the floating sidebar and the toolbar, and SHALL keep its content inside the safe area with the content inset. No new view SHALL use titlebar-separator, toolbar-background or custom blur code. Each new screen, sheet and state SHALL be registered in the Debug window snapshot list with fixed fixture data and rendered in light and dark, including the shipping registry's screens.

#### Scenario: Timeline chrome
- **WHEN** the chrome capture test renders Home in Timeline in light and dark
- **THEN** the toolbar region matches the detail ground with no band

#### Scenario: Snapshot list
- **WHEN** the snapshot list is read
- **THEN** it contains an entry for each library screen named in design.md D15

### Requirement: Hover feedback in Trash and folder selection

Trash and Move to a Folder SHALL show the ledger's neutral hover fill on the unselected row under the pointer. The selected row SHALL retain its full selection fill. A click SHALL select the clicked row, and restoring or moving an item SHALL require its corresponding explicit command.

#### Scenario: Hover another choice
- **WHEN** the pointer enters an unselected Trash row, a folder, or Top level and then leaves
- **THEN** the hover fill appears and clears, the selected row retains its selection, and the current responder and scroll position are preserved

#### Scenario: Select a destination and move
- **WHEN** the user clicks a folder or Top level and then chooses Move
- **THEN** the first click selects the destination and Move applies the selected destination once

### Requirement: Copy uses the shown dictation text

Copy SHALL use the same text as Dictations detail: a saved correction, then nonblank cleaned text unless the AI edit was undone, then nonblank raw text. Spaces, tabs, carriage returns and line feeds alone count as blank. Nonblank text SHALL keep its original bytes. A blank saved correction SHALL suppress Copy.

#### Scenario: A saved correction replaced the cleaned transcript
- **WHEN** a dictation has a saved correction
- **THEN** Copy in Home, Search and Dictations uses that correction, or leaves the pasteboard unchanged if the correction is blank

#### Scenario: Copy from an undone or legacy cleanup
- **WHEN** a dictation has no correction and the AI edit was undone or the saved cleanup is blank
- **THEN** Copy uses the same nonblank raw text shown in Dictations detail
