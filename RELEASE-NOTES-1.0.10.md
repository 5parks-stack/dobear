# DoBear 1.0.10

Fixes for moving work, finished goals and habit reminders.

- “Move to next free time” could put two blocks on top of each other when one of them could not move. It also now says when something lands after its due date.
- Repeating practice could still be planned after its goal or season had ended.
- A task part ticked late counted on the day you ticked it. It now counts on the day it was booked, as whole tasks do.
- A habit you had already ticked, or were resting from, could still remind you that day.
- Coming back to setup on the last day of a season could plan past its end.
- A note that Apple Notes lists twice could be added twice.
- After you took away access to Reminders, Settings still showed your old lists.
- A damaged planner file holding the same goal twice could make DoBear quit.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.10.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.10.zip): `1e57123720cb9187f3eaf9d12e893f18ce34062f447058b61ab135b02ee70853`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
