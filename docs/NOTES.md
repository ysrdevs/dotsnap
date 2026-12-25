# How Dotsnap works

An app that takes pictures of the screen, lets them be drawn on, and pins them above other windows. One Swift
package, no dependencies, AppKit drawn with layers. macOS 14 or later.

## Layout

```
Sources/Dotsnap/
  App/      start-up, the made-up screen for pictures and checks, the checks themselves
  Capture/  everything that talks to the screen: ScreenCaptureKit, the permission, the shortcuts, the
            overlay an area or a window is chosen on, and the capture from start to finish
  Editor/   the one renderer, the packer of PNG files, the editor's model, and the canvas marks are drawn on
  Kit/      the dot look: colours, dot text, small controls
  Menu/     the menu bar item, its menu, open at login
  Model/    captures and marks, the history, settings, shortcuts, the clipboard and files
  Pin/      pinned pictures, and the small picture in the corner after a capture
  Window/   the window: the list of captures, the open capture with its tools, settings, the welcome page,
            and the About window
  Update/   the daily look for a new version, the window that offers it, installing it
Resources/  Info.plist and the icon
Scripts/    build.sh, package.sh, identity.sh, the icon and the disk image's window
```

## Taking a picture

Everything the app knows about the screen comes through one protocol, `ScreenSource`: the screens, the windows
on them, where the pointer is, and a picture of a screen or of one window. `LiveScreen` is the real one, on
ScreenCaptureKit. `MadeUpScreen` draws a screen with three windows in code, for pictures and checks.

`LiveScreen` takes single pictures with `SCScreenshotManager`. A screen is a filter of that display with the
app's own windows left out (`LiveScreen.hidden`: every visible window of the app but the pinned pictures,
which are there to be seen), with the whole screen named as the part to take (`sourceRect`): left to itself
the picture starts at the top left of whatever is in it, which the real screen showed with a lone window.
A window of the app's that macOS has given no number (`windowNumber` of -1 or 0) is passed over
(`NSWindow.screenNumber`): the menu bar item's window can call itself visible and have none, and 1.0 stopped
at every capture on a Mac where it did. A
window is `SCContentFilter(desktopIndependentWindow:)`: the window by itself,
whole even where something covers it, with see-through corners. The pointer is never in a picture.

`Capturer.capture` is one capture from start to finish:

- **Whole screen**: the screen the pointer is on, at once.
- **Area and window**: every screen is taken first and shown still on an overlay (`OverlayController`), so
  what is chosen is what was there when the shortcut was pressed. An area is cut from that still picture
  (`Trim.crop`), in whole pixels, and gets pixels of its own (`Trim.owned`), so the picture of the whole
  screen is let go when the choosing ends. A window is asked for again by itself once it is clicked.

A picture's scale is what macOS hands over: a window 640 points wide that comes back 1280 pixels wide is at 2.
The scale is kept with the capture and written into saved files as dots per inch (72 times the scale), so a
Retina capture opens at the size it had on screen.

macOS is asked for a window without its shadow (`ignoreShadowsSingleWindow`). When Shadow Around a Window is on
the app draws its own (`Trim.shadowed`), the same on every Mac, on a see-through margin.

A shortcut and the button in the empty window start at once: the app's own windows are not in the picture. A
capture chosen from a menu of the app's own waits 0.35 seconds, as a menu fades after the choice and would be in it.

## Choosing

The overlay is one borderless window per screen, above everything, showing that screen's still picture. In
area mode the pointer has hairlines and a magnifier with the pixel under it; a drag lights the area, dims the
rest and shows the size in pixels. In window mode the window under the pointer is lit, found from the list
of windows taken with the pictures, front to back. Space changes mode and Esc gives up. An area belongs to the
screen the drag started on.

## Shortcuts

The three shortcuts are Carbon hot keys (`RegisterEventHotKey`), which need no permission and reach the app
whatever is in front. `Hotkeys.apply` registers what Settings holds: a shortcut needs Command, Control or
Option; the same keys twice go to the first way of capturing; keys another app holds are shown as taken.
While a shortcut is being set in Settings the others are paused, so pressing one sets it and does not fire it.

The menu bar item is there unless Settings switch it off (`showsMenuBarIcon`, `StatusItemController.apply`).
Without it the shortcuts still fire, and opening the app again shows its window: that is the way back in.

## Captures and marks

A `Shot` is one capture: when, how, from which app or screen, its size in pixels, its scale, its `Mark`s and
its crop. A `Mark` is one thing drawn on it (`arrow`, `line`, `box`, `text`, `highlight`, `hide`, `step`) with
two points in the picture's own pixels, a colour and a weight.

`Library` is the history. Each capture is a PNG of the untouched picture and a small copy for the list, in
`~/Library/Application Support/Dotsnap/Captures`, and `captures.json` holds the shots with their marks. So a
capture can be opened later and its marks moved or taken off: nothing is ever drawn into the kept picture.
The crop is kept the same way, as a rectangle. The history holds the last 20, 50 or 100; older ones are
deleted with their files. Files the user saved elsewhere are theirs and are never touched.

A small copy never shows a capture as it was before a change: after one it is made from the marks as they are
now, and its old file, which a busy disk may still hold for a moment, is not read again in that run. The old file
is taken away before the new marks are written, and a new one is written after them.

Files are written one after another off the main thread, and nothing waits for them but quitting. The room
they take, shown in Settings, is counted in the same line after the writes ahead of it (`Library.measure`), and
the row says it when it is known. It is counted again whenever a file comes into the folder or leaves it.

## Drawing

`Render` is the one place marks are drawn. The canvas, the clipboard, a saved file, a pinned picture and the
small pictures in the list all come from it, so they cannot differ. Hidden parts are drawn first, highlights
next, and everything else on top, each kind in the order it was made.

A hidden part is cut from another version of the whole picture: one made of blocks, each the average of what
it covers, or one blurred (`Hidden`). What is copied or saved holds only that; the pixels that were there are
not in it. A highlight multiplies its colour into the picture, as a marker pen does, with a thin wash so it
shows on dark pictures too.

The small picture in the list is drawn again after every change. Shrinking a whole screen for it takes several
frames, so once a capture is open the bare picture is made that small in the background, after the halves
(`Veil.small`), and the marks are drawn on a copy of it. It is used only for the same picture, part and size;
without it, as right after a new cropping, the whole picture is shrunk on the spot. It shows what is under
hidden parts, so it stays in memory and is never written.

`Editor` is the model of the open capture: the tool, the colour, the weight, the chosen mark, a crop being
dragged, and undo and redo as whole earlier states. `CanvasView` shows it: the picture fitted into the pane,
marks made by dragging, text typed in place, a chosen mark moved by its body and reshaped by its handles.
A capture opens with Select as its tool, not a drawing one: a click on a picture just opened draws nothing.

The dots behind the picture are one small picture of 32 by 32 dots, repeated in layers (`DotFieldLayer`), so a
window being resized moves and uncovers them and draws none.

### A closer look

Left alone the picture is fitted into the pane and never shown larger than it was on screen (`fit`). Scrolling,
pinching, `⌘+` and `⌘−` choose another size (`setZoom`), from the fit up to eight times the size on screen,
about the point under the pointer; `⌘9`, or a click on the size under the picture, goes back. What is larger
than the pane is moved (`pan`) by a drag of the Select tool on empty ground, by a drag with Space held, by the
middle button, or by scrolling with Option held, until an edge of the picture is a margin away from the edge
of the pane. The size and the place belong to the pane, not to the capture: another capture opens whole.

Only the part in view is drawn. The untouched picture is kept as it lies in that part, at the size on show
(`ground`), so that drawing a mark over it is a plain copy. Moving keeps what was in view and draws only the
strips that came into it, one by one: a clip of several pieces would have the whole picture worked out again.
From three screen pixels to one of the picture, and at whole multiples from two, pixels are drawn as plain
squares.

Working out a whole screen at a new size takes longer than a frame. So while the size is changing the picture
is drawn in a hurry: from the nearest of the halves, quarters and eighths made in the background when a capture
opens (`halves`), and on a Retina screen at half as many pixels each way. A moment after the last change it is
drawn once more at its best (`finishDrawing`). A window being resized does the same. Moving never hurries.

## Pins and the corner

A pinned picture is a borderless, non-activating panel at the floating level that joins every desktop
(`PinController`). It keeps the picture's proportions: scrolling or pinching zooms it between a fifth and four
times its size. A capture with see-through parts, such as a window with its shadow, is pinned with no frame
of its own.

After a capture taken while the window is closed, `CardController` shows it small in the corner of the screen
it came from for six seconds, longer while the pointer is on it. The card can be dragged out as a file, and
has buttons to copy, save and pin.

## Files and the clipboard

`Clipboard.copy` puts PNG and TIFF data on the pasteboard. `Exporter.save` writes `Dotsnap <date> at <time>`
as PNG or JPEG into the chosen folder, never over a file that is there. JPEG has no see-through parts, so what
was clear becomes white. A drag out of the app is a PNG written into a `Dragged` folder of the app's own,
which is emptied when the app opens.

Every PNG of a megabyte of pixels or more is packed by `Packer`, on up to eight cores where ImageIO uses one.
The picture is cut into strips of rows; each is packed by itself with the system's zlib and is an `IDAT` part of
its own, and together they are one ordinary stream. What stands before the pixels (size, colours, dots per inch)
is what ImageIO writes for one pixel of the same picture, with the real size put in, so a file says no more
and no less than before, and reads back as the same picture. No file is used unseen: `Packer.holds` takes the
finished one apart again and compares every pixel with what CoreGraphics draws for the picture, and what stands
before the pixels with ImageIO's own. `Packer` takes the layouts the screen and `Render` hand over (eight bits,
`RGBA` or `BGRA`, with or without alpha); anything else, and any file that is not right, is packed by ImageIO.

## Permissions

macOS asks the user about two things, and the app never brings either question up by itself: each comes
only when its button is pressed. The welcome page (`WelcomePane`, shown until Get Started is pressed or a
capture is taken) and the Permissions card in Settings show both through the same `PermissionControl`.

**The screen** is needed. `Permission.state` reads the answer (`CGPreflightScreenCaptureAccess`) and asks
nothing. The question itself (`CGRequestScreenCaptureAccess`) is shown by macOS once, ever, so the app notes
that it asked and the button leads to System Settings from then on. A capture tried without permission shows
the pane that explains it. After the switch is flipped macOS may quit and reopen the app.

**The folder captures are saved in** is optional, and matters only where that folder is the Desktop,
Documents or Downloads, or inside one (`FolderAccess.guarded`). macOS cannot be asked what it will say
without bringing its question up, so the answer is known only after it was asked: by the Allow button
(`FolderAccess.ask`, which only opens the folder) or by the first save into it. From then on
`FolderAccess.state` opens the folder to see. A save that macOS refuses says so, and where the switch is.

## About

About Dotsnap, in the Dotsnap menu and in the menu bar item's menu, opens a card of the app's own in place of
macOS's standard panel: the icon, the name, the version and build, a sentence on what the app is for, and five
lines that say who makes it, its licence, what it requires, and where its website and its source are. Under
them it says that pictures stay on the Mac, and whose the copyright is. Website, Source Code and Licence open
their pages in the browser; OK, Return, Escape and `⌘W` put the window away.

Every word comes from `About` in `Window/About.swift`, and what can be read from `Info.plist` is read from
there: the version, the build and the oldest macOS. The same copyright line is `NSHumanReadableCopyright`, so
the Finder's Get Info says it too. The links go through `About.open`, which a check replaces with its own, so
that no check opens a browser.

## Room for recording

Dotsnap takes pictures only. Recording the screen is planned, and the parts are split with that in mind:
`ScreenSource` is the only thing that knows ScreenCaptureKit, and a stream would be one more thing it hands
out; choosing an area or a window on the overlay is separate from what is then done with the choice; and a
`Shot` already says what kind of capture it is and where its file is.

## Updates

Once a day, unless that is switched off in Settings, the app asks GitHub for the newest release of
`ysrdevs/dotsnap`: one request, with nothing about the Mac in it. Nothing is downloaded until Install and
Relaunch is pressed. Then the release's disk image is downloaded and has to be the size GitHub gave. It is
opened read-only and out of sight, and the app inside is checked by macOS against one rule: it is Dotsnap,
signed with the developer's Developer ID, and notarized by Apple. Its version has to be newer than the one
running. It is copied beside the installed app and checked again, the two change places in one step, and the
new one is opened.

The notes shown are the release's text up to its `## Install` or `## Checksum` heading. A release needs a tag
that is a version (`v1.1`) and a `.dmg` with `Dotsnap.app` at its top.

## Checks and pictures

The checks run inside the app:

```bash
DOTSNAP_HOME=/tmp/dotsnap-check DOTSNAP_STILL=1 build/Dotsnap.app/Contents/MacOS/Dotsnap --self-test core
```

`core` covers the dot kit, shortcuts and their words, the sums that turn places on a screen into pixels, the
made-up screen, every way of capturing on it, the history and its files, every kind of mark drawn and read
back pixel by pixel, PNG and JPEG written and read, `Packer` beside ImageIO, the editor with undo and redo, the
canvas worked with a made-up pointer, pins, the corner card, the window and settings, the list and its small
pictures through hundreds of changes in no order, the welcome page and its two permissions,
what happens without permission, how long
drawing takes, and at the end that nothing was asked of macOS.

`update` covers versions, GitHub's answer, the notes, the update window's states, and an install on a copy in a
scratch folder; with `DOTSNAP_UPDATE_TEST_IMAGE=<a released .dmg>` it also installs that image under the real
rule.

`screen` is the real thing and is run by hand, as an app, so that macOS knows who is asking:

```bash
open -n -W --env DOTSNAP_HOME=/tmp/dotsnap-screen --stdout /tmp/dotsnap-screen.log --stderr /tmp/dotsnap-screen.log build/Dotsnap.app --args --self-test screen --real-screen
```

It asks macOS for permission if there is none, which only the person at the Mac can answer. Then it puts up a
small window of its own with four coloured squares and takes pictures of that window and nothing else: by
itself, and its screen with every other window left out, once alone and once on a backdrop of the check's own
that sits under everything else. It checks their size, scale and colours, the see-through corner, and that a
place on the screen is the same place in the picture. Only the part under the check's window is kept, in the
scratch folder. With `--real-folder` added it also asks macOS about the Desktop folder the way the Allow
button does: the folder is opened, and nothing in it is read or written.

With `DOTSNAP_HOME` set the app shows a made-up screen, keeps its settings and captures in that folder, keeps
its windows far off screen, uses a clipboard of its own, puts nothing in the menu bar, holds no shortcuts and
never asks macOS anything. Checks and pictures refuse to run without it.

| Switch | What it does |
| --- | --- |
| `DOTSNAP_HOME=<folder>` | A made-up screen, settings and captures in that folder, windows off screen, nothing asked of macOS |
| `--real-screen` | With `DOTSNAP_HOME`: the real screen all the same, for the `screen` check |
| `--real-folder` | With the `screen` check: macOS is asked about the Desktop folder too |
| `DOTSNAP_DEMO=<name>` with `DOTSNAP_CAPTURE=<png>` | A picture of a made-up scene: `editor`, `hide`, `text`, `crop`, `select`, `empty`, `settings`, `permission`, `welcome`, `about`, `area`, `window`, `desk` |
| `DOTSNAP_STEP=<number>` | How far along the scene is: how many marks are drawn, or how far an area's drag has got from 0 to 1 |
| `DOTSNAP_SIZE=1180x760` | The window's size in such a picture |
| `DOTSNAP_ZOOM=<per cent>`, `DOTSNAP_AT=<x>,<y>` | In a scene with a capture open: the picture that large, with that pixel of it in the middle |
| `DOTSNAP_CAPTURE_ICON=<png>` | A picture of the menu bar icon |
| `DOTSNAP_BACKDROP=none` | The picture with nothing behind the window |
| `DOTSNAP_UPDATE_DEMO=<state>` with `DOTSNAP_CAPTURE_UPDATE=<png>` | A picture of the update window with a made-up release |
| `DOTSNAP_UPDATE_FEED=<json or address>` | A made-up answer in place of GitHub's |
| `DOTSNAP_PERMISSION=granted`, `denied` | Stands in for macOS's answer about the screen in a scratch home |
| `DOTSNAP_FILES=unasked`, `granted`, `denied`, `free` | The same for the folder captures are saved in |
| `DOTSNAP_SET="key=value,…"` | Settings for one run, not saved |
| `DOTSNAP_SCALE=2` | Pictures at that scale whatever the screen |
| `DOTSNAP_STILL=1` | No motion, so a picture shows the settled state |
| `DOTSNAP_MENU=on` | The menu bar item even in a scratch home |
| `--self-test <name>` | Runs a check and exits |

## Icon and packaging

`swift Scripts/make-icon.swift Resources` draws the icon in code and writes `Resources/AppIcon.icns` and
`docs/icon.png`. Every size is drawn at that size.

`Scripts/package.sh` builds `dist/Dotsnap-<version>.dmg`: an Apple silicon build, signed with Developer ID and
the hardened runtime, notarized and stapled, in a laid-out image that is itself signed, notarized and stapled.
The app has no entitlements: taking pictures of the screen is guarded by the user's own yes, not by a
signature. The notary profile's name comes from `NOTARY_PROFILE` in the environment, then the untracked
`Scripts/local.env`. The image's window is drawn by `Scripts/make-dmg-background.swift` and laid out by
`Scripts/make-dmg-layout.swift`.
