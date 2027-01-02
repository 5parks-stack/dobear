# DoBear 1.0.9

Fixes for duplicate notes, open task panels and finishing setup.

- If Apple Notes was slow to answer, or you quit during a sync, a new note could appear twice. It is now recognised as the same note.
- With the cursor resting in a task’s title, description or tags, a change made in Reminders or another window could be put back to the old version when you closed the task.
- Closing the “done so far” box without typing could reopen a task you had ticked meanwhile.
- In setup, “Start season” could stop working if you switched mealtimes off, left setup and switched them on again in Settings.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.9.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.9.zip): `07b2797127ac6f69cffdb47447bf658770d1a3e529a2251c473d558bb6e69f86`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
