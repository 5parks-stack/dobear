# DoBear 1.0.3

Fixes for Apple Calendar and Reminders, focus time and saving.

- Moving a DoBear block in Apple Calendar did not move it in DoBear. It does now.
- A block moved in DoBear while Apple Calendar refused the change is now sent again.
- Changes in Reminders arrive within seconds, where they could take three minutes. Finished tasks with parts are no longer rewritten on every sync.
- Meetings you declined, and cancelled ones, no longer take up planning time.
- When your Mac slept past the end of a focus session, the sleep counted as focus.
- A block you deleted, planned again at the same time, showed twice when you dragged it and could not be deleted.
- Replan missed work automatically could move evening plans you had not missed. It now moves only what was missed.
- Undoing a plan could also undo privacy and work settings you had changed since.
- With DoBear open twice, one copy could overwrite the other’s newer changes. It now says so and saves nothing over them.
- Start fresh stops if your latest changes could not be saved first.
- Habit reminders follow a habit changed by the Coach or by undo.
- Numbers such as 1,500 or 72,5 are read the way your region writes them, and a very long number can no longer crash DoBear.
- Dates, habits and streaks where the clocks change at midnight, and planning around meals on night shifts.
- Editing an all-day event could add a day to it in Apple Calendar, and giving it a time did not work.
- A task due on a day, with no time, was due at midnight in Reminders. It is now due that day.
- On a Mac set to the Thai, Japanese or Hijri calendar, due dates reached Reminders centuries away, and dates read half in another language on a Mac not set to English.
- Locking a synced note in Apple Notes could empty it in DoBear. A locked note is now left alone.
- Quick capture read “Jan 5”, typed in December, as last January, “1.5 hours” as 5 hours, and “due tomorrow 5pm” as today. It also reads “5 Jan”, “by Friday”, “5.30pm” and “12-1pm” now.
- Calendar events go as soon as you withdraw calendar access.
- The Coach refuses a change that names two different items.
- New goal and New habit keep their heading while you type, and clicking Coach rules in Settings opens it.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.3.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.3.zip): `3f977c826027eea9c1ca63e167e3a833cf692086dae5af6b4fb1d22386b0891e`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
