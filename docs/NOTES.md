# How Dotsnap works

An app that takes pictures of the screen, lets them be drawn on, and pins them above other windows. One Swift
package, no dependencies, AppKit drawn with layers. macOS 14 or later.

## Layout

```
Sources/Dotsnap/
  App/      start-up, the made-up screen for pictures and checks, the checks themselves
  Capture/  everything that talks to the screen: ScreenCaptureKit, the permission, the shortcuts, the
            overlay an area or a window is chosen on, and the capture from start to finish
  Editor/   the one renderer, the editor's model, and the canvas marks are drawn on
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
  (`Trim.crop`), in whole pixels. A window is asked for again by itself once it is clicked.

A picture's scale is what macOS hands over: a window 640 points wide that comes back 1280 pixels wide is at 2.
The scale is kept with the capture and written into saved files as dots per inch (72 times the scale), so a
Retina capture opens at the size it had on screen.

macOS is asked for a window without its shadow (`ignoreShadowsSingleWindow`). When Shadow Around a Window is on
the app draws its own (`Trim.shadowed`), the same on every Mac, on a see-through margin.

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

A new capture's file is written away from the main thread, a moment after it was taken. Until it is known to be
on disk the library holds on to the picture (`unwritten`), however many captures came after it. When it cannot be
written, because the disk is full, it is held packed, and tried again with the next capture and before the app
quits.

## Drawing

`Render` is the one place marks are drawn. The canvas, the clipboard, a saved file, a pinned picture and the
small pictures in the list all come from it, so they cannot differ. Hidden parts are drawn first, highlights
next, and everything else on top, each kind in the order it was made.

A hidden part is cut from another version of the whole picture: one made of blocks, each the average of what
it covers, or one blurred (`Hidden`). What is copied or saved holds only that; the pixels that were there are
not in it. A highlight multiplies its colour into the picture, as a marker pen does, with a thin wash so it
shows on dark pictures too.

`Editor` is the model of the open capture: the tool, the colour, the weight, the chosen mark, a crop being
dragged, and undo and redo as whole earlier states. `CanvasView` shows it: the picture fitted into the pane,
marks made by dragging, text typed in place, a chosen mark moved by its body and reshaped by its handles.
A capture opens with Select as its tool, not a drawing one: a click on a picture just opened draws nothing.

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
it came from for six seconds, once it can be pasted, longer while the pointer is on it. The card can be
dragged out as a file, and has buttons to copy, save and pin.

## Files and the clipboard

Packing a whole screen takes a good part of a second, so `Capturer` does not wait for it. Everything of a new
capture is done on the library's one queue, in this order: the clipboard, the corner, the history's file, and the file
for the folder, packed. The small copy for the corner is made while the picture is packed. One rule keeps that as safe
as doing it on the spot: until all of that is done, the next one is not taken in, and it is not marked or cropped;
whoever wants to waits (`Library.settleNew`). So the picture as it was taken is never packed for anybody once something
on it is hidden, and nothing is ever handed out in another order.

One thing of the next capture does not wait: its look at the screen (`Capturer.look`), so that the picture is of the
moment the shortcut was pressed. The last capture is waited for right after, before there is anything to choose. While
the screen is being pictured the corner is not shown: macOS leaves out only the windows it knew of when it began.

What the queue leaves for the main thread goes through `Handback`, so
that whoever waits can do it there and then.

The clipboard is emptied the moment a capture is taken and gets the real data once that is packed, never a promise
of it. Pasting in between gives nothing, and not what was copied before. Whatever the user copies in between stays.

`Clipboard.copy` puts PNG and TIFF data on the pasteboard. `Exporter.save` writes `Dotsnap <date> at <time>`
as PNG or JPEG into the chosen folder, never over a file that is there. JPEG has no see-through parts, so what
was clear becomes white.

The folder may be on a slow disk or across a network, so its files are written on a queue of its own
(`Exporter.save`), and nothing but the next file for the folder waits for that. It is given nothing but packed bytes,
by the library's queue and by nobody else, so the files come in the order they were asked for and names are chosen one
at a time. A capture that saves itself may therefore be marked, or be gone from the history, before its file is in the
folder: the file is still of the capture as it was taken. At most eight packed files wait, the one being written among
them (`Exporter.mostWaiting`); past that the library's queue waits for the folder, and the next capture with it.
Quitting waits for both queues (`Library.settle`).

A drag out of the app is a PNG written into a `Dragged` folder of the app's own,
which is emptied when the app opens.

Save pressed by hand, in the window, the list, the corner or on a pin, goes the same way: the capture is taken as it is
at that moment, drawn and packed on the library's queue after everything asked for before, and written on the folder's. So
nothing done to it afterwards changes the file, not even deleting it, two saves never want the same name, and an app
that quits writes the file first. The window and the corner say `SAVED` once the file is there, the window only while
that capture is still the one on show. What went wrong there is told wherever the user is by then
(`Exporter.report`); the list and a pin say nothing either way.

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
made-up screen, every way of capturing on it, the history and its files, a capture's way to the clipboard and the
folder with a slow disk, a full one and an app that quits, saving by hand with the capture changed or gone right
after, a folder that takes its time, is full or goes away, a capture begun while the last one is on its way,
all of that and more in sixty orders drawn from fixed
seeds, every kind of mark drawn and read
back pixel by pixel, PNG and JPEG written and read, the editor with undo and redo, the canvas worked with a
made-up pointer, pins, the corner card, the window and settings, the welcome page and its two permissions,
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
