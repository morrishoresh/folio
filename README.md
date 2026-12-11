# Folio

Picture viewer that builds albums from folders, reads Picasa metadata, and runs slideshows.

## Albums

- An album is one or more folders, optionally including subfolders.
- **New Album from Folder…** (⌘O).
- **New Albums from Subfolders…** (⇧⌘O): one album per immediate subfolder, placed in a sidebar group named after the parent. Subfolders that already are albums move into the group.
- In the sidebar, each album expands into its folder hierarchy. Selecting a folder shows its photos; the Include Subfolders toolbar toggle switches between the folder's whole subtree and only its own photos.
- Ignore rules, global (Settings > Ignore) plus per album (Album Settings toolbar button):
  - Folder names, matched at any depth, case-insensitive, `*` and `?` wildcards. `foo` skips every folder named `foo`.
  - Specific folders, with everything below them.
  - File types by extension (`png, gif`).
- Right-click a folder in the sidebar: Ignore This Folder, Ignore Folders Named "x" in This Album, or in All Albums.
- Hidden files and folders (including Picasa's `.picasaoriginals` and Folio's `.folio-backup`) and packages are always skipped.

## Browsing

- Grid: arrow keys move, Return/Space or double-click opens a photo. I (or the Info button) shows the selected photo's info in the inspector.
- Viewer: ←/→ previous/next, Esc/Return back to grid, I info panel.
- Thumbnail strip: a floating HUD panel over the bottom of the photo, styled after AppSwitcher's ⌘⇥ panel. It slides in when the pointer nears the bottom edge and out 0.5 s after it leaves; T (or the toolbar button) brings it in and keeps it until T is pressed again. The selection follows the pointer: that thumbnail is enlarged on a highlight with its name (and caption) underneath; clicking opens it. Resting the pointer near either end scrolls the strip, faster nearer the edge. The open photo is outlined.
- Zoom and pan:
  - Keyboard: + / − zoom, 0 fit to window, 1 actual size (also ⌘+, ⌘−, ⌘0, ⌘1 in the View menu); arrow keys pan while zoomed in.
  - Trackpad: pinch (or ⌘/⌥ + two-finger scroll) to zoom, snapping back to fit when near it; two-finger scroll to pan; two-finger double-tap toggles fit / 100%.
  - While fitted to the window, dragging the photo left or right moves it with the neighboring photo sliding in beside it; past 15% of the view it opens that photo, shorter drags spring back.
- Arrows: hovering near the left or right edge (middle of the height) shows a previous/next button on a translucent circle.
- Moving to the next or previous photo (drag, arrows, ←/→, toolbar) slides the neighbor in; jumping further (thumbnail strip) crossfades.
  - Mouse: scroll wheel zooms at the pointer (⇧ + wheel pans), drag to pan, double-click toggles fit / 100%. A Magic Mouse scrolls like a trackpad: it pans, and zooms with ⌘ or ⌥.
  - The full-resolution image is loaded once the zoom needs more pixels than the screen-sized one.
- Info panel (I), a translucent layer over the right side of the photo: name, folder, rating, caption, tags, people, plus camera (model, lens, software), exposure (focal length, aperture, shutter, ISO, exposure compensation, mode, metering, flash, white balance), file (date taken, dimensions, size, format, color profile) and GPS location with Open in Maps.
- Select several albums and folders in the sidebar (⌘-click, ⇧-click) to browse their photos together, without duplicates.
- Search matches name, caption, tags, people and Picasa album names. Scope: **Selected Folders** or **All Albums** (scope bar under the search field, or the picker at the top of the Filters panel).
- Filters panel: starred/rated, tags, people (AND across selections), using the same scope.

## Opening photos from Finder

- Photos from Finder open in **Folio Viewer**, a separate app inside Folio.app (`Contents/Helpers`). It has its own process, settings and memory cache, and no Dock icon, menu bar or ⌘⇥ entry, and writes nothing to Folio's cache, so viewing a photo never opens or changes Folio and the other way round. It quits when its last window closes.
- Settings > Finder > **Use Folio Viewer** makes it open JPEG, PNG, HEIC, TIFF, GIF, WebP, RAW and the other formats Folio reads (**Use Preview** switches back). It is also listed under Open With for any image.
- A photo opened from Finder shows in its own window: no title bar and square corners, the photo fills the window. The window takes each photo's shape (fitted to 75% of the screen, small photos enlarged), resizing around its center when switching photos; resizing it by hand keeps the photo's shape and makes every photo that much larger or smaller. It opens growing slightly and fading in. While it is the active window, the desktop and other windows are darkened, as if behind tinted glass (click-through: clicking them switches to them). The window is never smaller than the control panel plus the thumbnail strip, nor larger than the screen. The thumbnail strip holds the other photos in its folder, sorted by name; opening several photos at once shows only those. There is only one viewer window: opening another photo while it is open shows that photo in it (switching to it when it is already in the thumbnail strip) and brings it forward.
- Zoom, pan, swipe, side arrows and the thumbnail strip work as in the main viewer.
- Control panel: a HUD panel at the top (close/minimize/full screen, previous/next, zoom, name and position, thumbnails, info, Show in Finder, Open With, settings). It shows briefly on opening, slides in when the pointer nears the top edge and out 0.5 s after it leaves; C keeps it shown until C is pressed again. Dragging its background, or the top 100 pt of the photo, moves the window (not in full screen, where the top of the photo pans and swipes like the rest).
- Settings (gear button): transparency and blur of the background behind the viewer, kept across launches; Reset restores the defaults (70% transparent, no blur).
- Open With: the button shows the default app's icon and name and opens the photo in it; the chevron next to it lists every app that opens the photo (default checked) and opens it in the one picked. The default is set in Settings > Open With > Default app (Preview until one is chosen), kept across launches.
- I (or the info button) shows the info panel as a translucent layer over the right side of the photo.
- Esc closes the window (or fits the photo first, when zoomed in).

## Slideshow

- ▶ in the toolbar plays the shown photos, starting at the selected one (Settings > Slideshow: interval, shuffle, loop, crossfade, captions).
- Covers the whole screen, menu bar and Dock included, with no window buttons. Space pauses, ← / → step, Esc ends it.
- Switching to another app hides it; it reappears on returning to Folio.

## Picasa metadata

Read from `.picasa.ini` / `Picasa.ini` in each folder, plus the image's own IPTC/XMP and any `.xmp` sidecar:

- `star=yes`, `caption=`, `keywords=`, named `faces=` (names from `[Contacts2]` and Picasa's `contacts.xml` if present), `albums=`, `rotate=`.
- Picasa's non-destructive rotation is applied when displaying.

**Convert Picasa Metadata…** (album ⋯ menu) writes it as standard XMP:

| Picasa | XMP |
|---|---|
| tags, IPTC-IIM keywords | `dc:subject` (IPTC Keywords kept in sync) |
| caption | `dc:description` |
| star | `xmp:Rating` = 5 |
| named faces | MWG regions (`mwg-rs:Regions`) |
| albums | `lr:hierarchicalSubject` `Picasa Albums\|<name>` |
| rotation | EXIF orientation (JPEG/PNG/TIFF only; then removed from `.picasa.ini`) |

- **Image file** mode: metadata is added to JPEG/PNG/TIFF/HEIC without re-encoding pixels; other formats (RAW) get a sidecar `name.xmp`.
- **Sidecar only** mode: originals untouched.
- Existing values are kept; only missing data is added. Re-running is a no-op.
- Each changed file is first copied to a hidden `.folio-backup` folder next to it (on by default). File dates and permissions are preserved.

## Storage

All in `~/Library/Application Support/Folio/`; nothing is written to album folders except by Convert Picasa Metadata.

- `library.json`: albums and settings.
- `Cache/albums/`: last scan of each album (file list and metadata). Shown at once on open; then the folders are rescanned and only files whose size, modification date, status-change date or sidecar changed are re-read. `.picasa.ini` files are always re-read.
- `Cache/thumbnails/`: grid thumbnails (512 px JPEG).
- Trimmed automatically 10 s after launch and shortly after each scan or album deletion:
  - scans of deleted albums,
  - thumbnails of photos no longer in any album (deleted, changed, or now ignored),
  - then the least recently used thumbnails, down to 90% of the limit in Settings > Cache (default 2 GB).
- Settings > Cache also shows the size and clears the cache.

## Build

```sh
./build.sh            # builds build/Folio.app, with Folio Viewer inside
./build.sh install    # also copies it to /Applications
```

Requires Xcode (SwiftUI macros are not in the Command Line Tools). macOS 14+.

## Limits

- Direction of Picasa's `rotate=rotate(n)` (taken as n × 90° clockwise) and whether face rectangles are relative to the rotated image are not verified against a real Picasa library. Check a few rotated photos with faces before converting.
- HEIC rotation is not converted (stays in `.picasa.ini`).
- Built with `--cert IDENTITY` or `--bundle-id`, Pictures/Desktop folder access carries over to new builds; signed ad hoc (the default), macOS asks again after each rebuild.
