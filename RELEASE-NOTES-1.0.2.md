# DoBear 1.0.2

Fixes for late-night events and for Plan next week.

- A new event added after 11 pm was booked at midnight at the start of today, a day early. It now goes to tomorrow.
- Plan next week, in the weekly review, left out tasks you missed. They now get a new time that week.
- A goal set to a number of sessions a week could get several of its tasks on one day. They now go on different days where there is room.
- Plan next week no longer shows tonight’s habits as not placed.

If you added events after 11 pm with an earlier version, check that they are on the right day.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.2.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.2.zip): `9590257dab79d5be3284a221044612fd52d5cfca52710652f7f5d0c33164fd11`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
