# Dotsnap

Screenshots you can mark up and pin. Free and open source, for macOS 14 or later on Apple silicon.

[dotsnap.app](https://dotsnap.app)

Press a shortcut, drag over what you want, and the picture is on the clipboard. Point at it with an arrow, hide what nobody should read, number the steps, or pin it on top of your other windows while you work.

![Dotsnap with a captured window open: part of it hidden, a box, an arrow, two numbered steps and a highlight drawn on it](docs/window.png)

## Install

Download the latest disk image from [Releases](https://github.com/ysrdevs/dotsnap/releases/latest), open it and drag Dotsnap to Applications. It is signed and notarized.

The first time it opens, Dotsnap shows the two things macOS will ask you about and what each is for:

- **Screen recording**, which a capture needs. The switch is in System Settings, under Privacy & Security, Screen & System Audio Recording.
- **The Desktop folder**, only if you save captures there.

macOS asks nothing until you press Allow, and both are in Settings afterwards.

![The welcome page: screen recording, which is needed, and the Desktop folder, which is optional, each with what it is for and an Allow button](docs/welcome.png)

It keeps itself up to date: once a day it asks GitHub which version is the newest and shows what changed when there is a new one. A new version is installed only when you press Install, and only if macOS confirms it is Dotsnap, signed by its developer and notarized by Apple.

## Capture

| | Shortcut | What it takes |
| --- | --- | --- |
| Area | `⇧⌘2` | What you drag over. A magnifier shows the exact pixel under the pointer, and the size is shown as you drag |
| Window | `⌥⇧⌘2` | The window you click, by itself, with a soft shadow or without |
| Whole screen | `⇧⌘1` | The screen the pointer is on |

While choosing, Space switches between an area and a window, and Esc cancels. The shortcuts can be changed or switched off in Settings, and every capture is also in the menu bar item's menu. Settings can take the item out of the menu bar: the shortcuts work without it, and opening Dotsnap again shows its window.

![Choosing an area: the screen dimmed, the area lit, its size beside it](docs/area.png)

A new capture is copied at once, and shown small in the corner of the screen for a few seconds: drag it into another app, copy, save or pin it from there, or click it to open it. Settings can also save every capture to a folder as it is taken.

## Mark up

Nine tools, eight colours, three weights:

- **Arrow**, **line** and **box**. Shift keeps a line straight and a box square.
- **Text**, typed where you click.
- **Highlight**, like a marker pen.
- **Hide**: pixelate or blur what nobody should read. Nothing of what was under it is left in the copied or saved picture.
- **Steps**: click to number things 1, 2, 3.
- **Crop** to the part you want. The rest is kept, and can be brought back.
- **Select** a mark to move it, change it or delete it. A capture opens with Select chosen, so a click draws nothing until you pick a tool.

Marks stay marks: a capture in the history can be opened again and changed. Undo and redo work as everywhere.

### A closer look

Scroll over the picture, or pinch on a trackpad, to see it larger: up to eight times its size on screen, about the point under the pointer. Scroll back for the whole picture, or click the size shown under it. `⌘+` and `⌘−` do the same in steps, and `⌘9` shows the whole picture.

Larger than the window, the picture is moved by dragging it with the Select tool, by holding Space and dragging with any tool, or by scrolling with Option held. Every tool works at any size, and looked at closely enough a capture shows its pixels as they are.

![A capture at twice its size, with an arrow, a box and a numbered step on it](docs/closer.png)

## Pin

Pin puts a capture in a small window that floats above everything, on every desktop. Drag it to move it, scroll or pinch to resize it, double-click to open it in Dotsnap, press Esc to close it. Pin as many as you like.

![A captured chart pinned above another window, and the newest capture shown in the corner of the screen](docs/pinned.png)

## Copy, save, drag

- **Copy** puts the picture on the clipboard, marks and all.
- **Save** writes a PNG or a JPEG into the folder chosen in Settings, the Desktop to begin with.
- **Drag** the picture out of the window, or out of the corner of the screen, into any app that takes a file.

A capture from a Retina screen is saved at its full size and marked as such, so it opens at the size it was on screen.

## History

The last 50 captures are kept in the window's list, newest first, with what was drawn on them. Settings changes that to 20 or 100, and Clear History empties it. These are Dotsnap's own copies: a file you saved is never touched.

## Privacy

Dotsnap looks at the screen only when you press a shortcut or choose a capture. Pictures stay on this Mac, in Dotsnap's own folder and wherever you save them. There is no account and no analytics.

Dotsnap uses the network for one thing: once a day it asks GitHub which version is newest. That can be switched off in Settings.

## Good to know

- The pointer is not in the picture.
- While you choose an area the screen is shown still, so an open menu stays open in the picture.
- A window is captured whole, even where another window covers part of it.
- Dotsnap's own window is left out of a capture. Pinned pictures are left in, since they are there to be seen.
- One capture is one screen: an area cannot span two.
- It takes pictures only. Recording the screen as video is planned for a later version.
- About Dotsnap, in the Dotsnap menu, says which version you have, who makes it and where its website and source are.

## Build

```bash
Scripts/build.sh release
```

Needs Xcode's command line tools (Swift 6). The app is built into `build/`. `Scripts/package.sh` builds the notarized disk image, and `docs/NOTES.md` explains how the app works inside and how it is checked.

## Licence

MIT.
