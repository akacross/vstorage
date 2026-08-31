# vstorage

Vehicle storage for SA-MP roleplay, as a window and a command instead of a
dialog you page through.

The server keeps your stored vehicles behind a dialog. This reads that dialog
once, remembers what is in it, and lets you spawn or store a slot by number or
by part of the vehicle's name - `/v 3`, `/v infernus` - without opening
anything. What is currently out is tracked, so the list on screen matches the
garage rather than the last time you looked at it.

![The vstorage settings window](media/menu.png)

## Two servers, one seam

| | Horizon Roleplay | Paraiso Roleplay |
|---|---|---|
| the storage command | server specific | server specific |
| the list | read from the storage dialog | read from the storage dialog |

The server is detected from its name on connect and the matching reader is
selected. On a server neither reader knows, the mod goes inert rather than
guessing - it will not answer a dialog it does not understand.

## The store is keyed by server AND by character

The same character name on another server is a different garage, and slot 7
there is a different car. Both are part of the key, so switching servers or
characters shows that garage rather than a merged one.

## Install

Drop the contents of the zip into your `moonloader` folder, keeping the tree.
Everything it needs is in `lib/` and `resource/`.

If a file under `lib/akacross/` or `lib/vstorage/` is missing or truncated, the
script repairs it from this repository on the next load and reloads itself.

## Commands

`/v`, `/vstorage` and `/vst` are the same command.

| | |
|---|---|
| `/v` | open the window, or the server's dialog |
| `/v [slot]` | take out or store that slot |
| `/v [name]` | the same, by partial vehicle name |
| `/v settings` | the settings window |
| `/v refetch` | clear the list and read it back |
| `/v help` | the command list |
| `/resetvst`, `/rvst` | clear the stored list |

Every bind is rebindable on the Keybinds tab.

## Settings

**Storage** (what the list shows and how it behaves) and **Window** (colours,
border, padding, anchor, with a live preview), plus the shared **Keybinds** and
**Interface** tabs.

The menu and the on-screen list scale independently - the settings window is
read up close, the list is read at a glance.

## Notes

Answering a storage dialog is a decision the server acts on, so two scripts
answering one dialog is not a race that settles itself: the second response
lands as a fresh selection against the menu the first one opened, and the
visible result is the wrong car spawned or sold. `akacross.dialog` resolves one
owner per logical dialog, and the loser stays completely passive.

The mod coexists with autobind on the same basis: while both are loaded this
script owns the storage dialog, the window and the commands, and unloading it
hands the feature straight back.
