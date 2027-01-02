# DoBear 1.0.4

Fixes for habits, private goals and erasing your planner.

- An older planner with an extremely large goal number could crash DoBear when it opened.
- Ticking a habit you do a few times a week could finish every session left that week. It now finishes one, and clearing the tick leaves other days alone.
- Archiving a private goal could copy its tasks to Apple Reminders. They now stay out. Tasks already copied are not removed.
- After you erased your planner, reminders, notes, meetings or a running focus session from the old one could come back.
- If you erased your planner but kept its calendar events, reconnecting Apple Calendar could delete them.
- The warning that your changes could not be saved could disappear too early.
- A date suggestion you had not kept yet could still move a date you had since fixed or changed.
- A Coach change could put a task in a list you had since deleted.
- A task open in two windows could get its old condition back.
- Notes and journal entries no longer link to deleted tasks and goals. The links return if you restore them.
- A done block of a deleted task could come back as open work when you unticked it, until you reopened DoBear.
- Quick capture could read part of a code, or a tag such as #30m, as a time or length.
- If your Mac’s clock went back, an interrupted focus session could end before it started.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.4.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.4.zip): `1bcfc8a79f1b5c41fdac6506a3df3758c5b1619f338adcfca335c3bbd5d60cc3`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
