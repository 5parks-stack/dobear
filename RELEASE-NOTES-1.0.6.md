# DoBear 1.0.6

Fixes for lost typing, days around midnight and after a flight, Reminders, Calendar, Coach and Insights.

- Notes typed just before you left a note or quit DoBear could be lost. They are now kept.
- A note, or a task’s notes, changed in one place could be put back to its older words by another window or card that was still open.
- A review you closed before saving lost what you had typed. It is still there when you open it again. An unsigned season letter is kept as a draft.
- Opening a planner file with an impossible number or date in it could crash or freeze DoBear.
- After you travelled to another time zone, due dates and other whole days could move to the day before.
- Between midnight and the end of a late work day, finished tasks, habits, the daily review and “Move to tomorrow” could use the wrong day.
- Protected time could not run up to midnight or past it.
- Setup could lose a renamed season when you went back, and showed an exam date you had not set.
- Quick capture now reads evening times and “in 2 hours” correctly, and leaves web addresses and brackets alone.
- Taking the date off a repeating reminder could stop Reminders from syncing.
- Undoing a change could break a block’s link to Apple Calendar and leave a second copy there.
- Marking an either/or task partly done, or reopening one, could lose its other choice or its finished parts.
- Restarting a paused Pomodoro round showed the wrong time left.
- A blocked app that was slow to open could stay in front.
- The focus sound went silent for the rest of a session when headphones were connected or unplugged.
- Something you asked Coach while it was still answering was dropped. It now waits its turn, and Undo takes back all the tasks Coach added at once.
- A task dropped on Today could land on top of a meeting that was already on.
- Insights showed “this week” for other weeks, and a forecast for seasons that had ended.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.6.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.6.zip): `38828d39c2bbaf9f5b4219527aae5f8ebc1c5abdf16678046ef4a7e0bd12ba08`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
