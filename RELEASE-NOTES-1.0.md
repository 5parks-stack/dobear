# DoBear 1.0

The first public release of DoBear, a Mac planner that turns a season of goals into time on your calendar.

## What is in it

- Plan a season of goals, break them into milestones and tasks, and let DoBear place the work in your free time.
- See why each goal is on track or behind.
- Set different work hours per day, keep lunch and dinner free, and choose for each calendar whether to show it and keep its time busy. DoBear asks whether an all-day event is work-free.
- Switch on Follow-ups for a calendar and Today asks “Any follow-ups?” after its events. The tasks you add stay linked to the event.
- Focus sessions that can block distracting apps, plus a Chrome extension that blocks websites.
- A desktop bear that keeps you company while you focus, shows your progress and holds the timer. Turn it off in Settings if you’d rather work alone.
- A Block ended card with Didn’t start, Keep going, Start next and Done, and a check on interrupted sessions.
- Reminders only in work hours by default, apart from block starts. Updates are grouped, with at most nine notifications a day.
- Daily and weekly reviews and a season recap.
- Next week fills up to each goal’s weekly hours, at the times you chose. Tell the weekly review it was too much and DoBear lightens the next one.
- An optional Coach through Claude Code, Codex or LM Studio. It is off by default and you choose what it can see. Use Draft with Coach for a plan, add your own Coach rules, or turn on a morning briefing.

Everything stays on your Mac. DoBear never goes online by itself, and there is no account, no analytics and no crash reporting.

## Install

Paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.zip` below, unzip it and move `DoBear.app` to Applications. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

The Chrome extension is in the `ChromeExtension` folder of the source code (download it below). See the README for the pairing steps.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel.

## Known limits

- This is a beta, so some things may still be rough. Please report anything that looks wrong.
- macOS asks for permissions again after each update, because the app is signed ad hoc.
- DoBear does not check for updates. New versions are posted on this page.
- The Coach can’t make repeating tasks or change events in your other calendars.

## Checksum

SHA-256 (DoBear-1.0.zip): `e8394e899f4ccca5d127149cbbf7c534b9f3c07ab26207a111cae0af10cc8dd6`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues
