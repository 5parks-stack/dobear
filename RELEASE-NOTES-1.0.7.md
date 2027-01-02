# DoBear 1.0.7

Fixes for calendar events near the end of a month, lost typing, private items, time zones and Reminders.

- Near the end of a month, or while the calendar showed another month, DoBear had not loaded all of the next two weeks’ events. “Move to next free time” could land on a meeting, and Upcoming could leave events out.
- After you travelled to another time zone, reminders already waiting could show the old time and events could be out of date.
- A milestone, topic, exam, task part or blocked website still in its field when you saved or closed was lost. So were the “Learned” and “Shipped” lines.
- Editing a goal marked private only in Coach’s settings could open it to Coach.
- A task with a private tag could go to Reminders if its capitals differed from the ones in Settings.
- The daily review’s “Already booked” list showed the names of private events. It now says Busy.
- Undoing a change to a task could put back an older title, note or due date after you had edited it in Reminders.
- Goal progress such as 2.5 of 10 km showed as 2, and some units were given a second s.
- Time asleep could count towards the app in front if a focus session ended before the Mac woke.
- An old habit button could clear ticks and rest days added since.
- The journal could leave out focus time from a session that ran over more than one midnight.
- With different hours on some days, a task could show as overdue on one screen and not on another late at night.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.7.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.7.zip): `c065bcaeae8264dda8ec2e6ea775ca3b56b7cc09662d7895b1b7cbca3b5ffcc8`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
