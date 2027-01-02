# DoBear 1.0.8

Fixes for lost typing, undo, slow planners, syncing, focus totals and finished goals.

- Text you had typed could be lost when its window or page closed: a quick note, “Why this goal”, a weight or percentage, and a website in the focus block list. It is now kept.
- Undo could change things behind a form you had not saved yet. It now stays inside that form.
- Cards that open by themselves could take the keyboard while you were typing. The missed work review now waits until you have finished.
- Escape now closes the focus result card and the break cards.
- Today, the calendar and Insights were slow in a planner with years of use.
- A change made while Reminders or Notes was still syncing could wait for the next sync. It now goes straight after.
- Moving a block could count its reminder twice towards the day’s alerts, and a deleted habit could still remind you.
- “Move to next free time” could move blocks you had already ticked.
- Focus sessions that overlapped were counted twice in Insights and season reviews, and charts could count minutes from outside their dates.
- Goals, exams and milestones from finished seasons, or from goals you had finished, archived or deleted, could still show on Today, in search or in the weekly review.
- Season progress could start counting before the season did.
- Saving a habit could clear ticks made while it was open, and cancelling a goal edit could undo newer changes to its tasks.
- In setup, habits and hours were lost if you switched them off and on again, and a commitment could lose its new name when its days changed.
- “Draft tasks” in Coach closed with nothing if Coach was still answering. It now waits for the reply.
- With no work days set, the calendar’s work week was empty. It now shows the whole week.
- The desktop bear could jump when dropped at the edge of the screen.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.8.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.8.zip): `5b6adfcf284ea4d1d4fa542203ee1a80c146ec8cd82e54c3a94146670f300281`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
