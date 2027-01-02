# DoBear 1.0.5

Fixes for Apple Notes, Reminders, Calendar, Chrome blocking and Coach.

- With Apple Notes sync on, symbols such as &, quotes and web links in a note could be garbled, and lines could gain blank ones between them. Notes that were changed this way are put right from Apple Notes at the next sync, unless you have edited them since.
- Words typed while a note was being copied to Apple Notes for the first time could end up in a second copy of the note.
- Undoing an edit to a synced note could make a second copy in Apple Notes.
- An incomplete answer from Apple Notes could look like you had deleted notes. That sync now stops instead.
- Ticking a part of a task could wipe notes you had added to it in Reminders.
- A reminder you copied in Reminders could take over another task’s link.
- Changes made while a Reminders list was read-only were not sent once you could edit it again.
- A block you moved could appear twice in Apple Calendar after Calendar had reset its events.
- If DoBear could not make its own calendar, it could use your default one. It now asks you to pick.
- After you quit DoBear, Chrome could keep sites blocked until the focus session’s planned end. They now come back within a few minutes. Locked sessions still hold.
- Time your Mac spent asleep could count as time in the app you had open.
- Coach could propose removing, pinning or deleting something you had told it not to.
- When you named a day and an evening time, Coach could propose that time on another day.
- Coach could book over a block it was not allowed to remove.

Using the Chrome blocker? Replace your copy of the extension with the `ChromeExtension` folder from this release’s source code, then press reload on **DoBear Blocker** in `chrome://extensions`. Everything else works without this.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.5.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.5.zip): `4fd55402cb2195c6d19212e948bee8f5c703abb2bce9e03a4e24e8ac700325f1`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
