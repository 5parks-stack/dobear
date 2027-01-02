# DoBear

**DoBear is a free Mac planner that helps you set goals, plan your week and reschedule missed work.**

Start with a rough idea, like launching your first app. Pick a starter plan or build your own. DoBear helps you break the goal into milestones, decide what to do first and check how much work fits into the next 12 weeks.

Already have a task list? Give each task a time estimate. DoBear finds openings around Apple Calendar and proposes a schedule. Miss a block on Tuesday? Choose **Replan** to find another time. You review the changes before keeping them.

DoBear is free, and its code is public so you can check how it works. Planning and Replan work offline without an account or AI. The optional Coach works with Claude Code, Codex or a local model in LM Studio.

![Two missed tasks on Wednesday. Pressing Replan finds new times for both, one is moved earlier, and Keep saves the plan](screenshots/replan.gif)

*Two tasks were missed on Wednesday morning. Press Replan, check the new times, then press Keep.*

If DoBear helps you, a star helps other people find it.

## How it works

1. **Set a season.** Pick up to 26 weeks, choose your goals and say how many hours a week each one gets. DoBear tells you when that is more time than you have.
2. **Break it down.** Give each goal milestones with dates, then the first few tasks. Starter plans help if you don’t know where to begin.
3. **Plan the week.** DoBear reads your calendar, keeps your work hours, meals and rest days, and proposes a time block for each task.
4. **Do the work.** Start a focus session from a block. It can block distracting apps, and websites in Chrome, until you finish.
5. **Adjust.** When a day goes wrong, **Replan** finds new time for what you missed, starting with what is due. Work missed over a week ago goes back to your list.
6. **Review.** Short daily and weekly reviews show what got done, what slipped and which goals need attention.

In **Settings › General**, turn on **Leave past events alone** to stop offers of new times for exams, flights or appointments once their due time has passed. It is off by default.

## What’s in it

**Goals.** Each goal shows whether it is ahead, on track, behind or at risk, and why, such as “50% done, 62% expected”. Exams, projects, habits you want to keep up and things outside your comfort zone are measured in different ways, because hours don’t suit all of them. A “Not doing this season” list keeps new ideas from taking over.

**Today and Calendar.** Today shows one Top Thing, what’s on now, and how much free time is really left. The calendar has day, three-day, week and month views. You can drag blocks around, protect time for one goal, or hold a slot while you wait for someone to confirm.

![A week in DoBear, with goal work placed around meetings](screenshots/calendar-week.png)

**Tasks.** Add a task from any app with ⌘⇧A by typing something like “Draft intro tomorrow 45m”. Tasks can have parts, wait for something, or depend on each other. If one stalls, **I’m stuck** offers a smaller next step.

**Focus.** Run a continuous or Pomodoro timer in a small window or the menu bar. Blocking can be off, soft (with a five-minute unlock) or hard. You can also lock a session so it can’t be ended early.

**A desktop bear.** While you focus, a small bear sits at the bottom of your screen. It opens the files for your task, then gets out its laptop, and the timer folds into it. The bar over its head fills as you work. Click the bear to see the time left, then click the time to open the timer. It frowns if you open something you blocked, naps when you pause and cheers when you finish. You can drag it along the screen, change its size or turn it off in **Settings › Focus & blocking**.

![The desktop bear at its laptop in front of the calendar, with a green progress bar and 32 minutes left](screenshots/desktop-bear.webp)

**Habits, notes and journal.** Habits can be daily, on set days or a few times a week, with rest days that don’t break a streak. Notes link to goals, tasks and events. The journal has morning and evening templates.

**Insights.** See planned time against actual time, when you focus best, and where your hours went. Share your focus clock or your season’s climb as a picture. It’s made on your Mac and goes nowhere until you choose.

**On your iPhone.** There is no iPhone app yet, but blocks go to a DoBear calendar in Apple Calendar and tasks sync with Apple Reminders. With iCloud on, both appear on your phone, and moving a block or ticking off a task there updates your Mac.

**An optional Coach.** Connect Claude Code, Codex or a local model in LM Studio, then ask for changes in plain words: “move the gym to Thursday”. You choose what it can see, and nothing changes until you press **Keep**. It is off by default, and everything else works without it.

![Coach proposes moving a task to Thursday morning for review](screenshots/coach-proposal.webp)

## Is it for you?

DoBear can help if you’re unsure where to start or your plans keep slipping. You might be studying for an exam, starting a side project after work or trying to get your first customer between classes.

It probably isn’t for you if you want a simple to-do list, need Windows or Android, or plan together with a team.

## Requirements

- macOS 15 (Sequoia) or later, on Apple Silicon or Intel. The download is a universal app.
- Optional: Google Chrome, for website blocking.
- Optional, for the Coach: Claude Code, Codex or LM Studio.

## Install

This beta hasn’t been notarised by Apple. Check the [installation notes](#why-macos-shows-a-warning) before you start. You can also [install the ZIP without Terminal](#install-without-terminal).

Open **Terminal** (press ⌘Space, type Terminal, press Return), paste this and press Return:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

It downloads DoBear from dobear.app, or from GitHub if that is slow, checks the file against its published checksum, puts DoBear in Applications and opens it. It never asks for your password, and running it again updates DoBear and keeps your planner. You can [read the script](scripts/install.sh) first.

### Install without Terminal

1. Download `DoBear-1.0.10.zip` from the [Releases page](https://github.com/5parks-stack/dobear/releases), unzip it and drag `DoBear.app` into Applications.
2. Open DoBear and click **Done** when macOS says it can’t check it.
3. Open **System Settings › Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to the DoBear message and enter your password.

### Why macOS shows a warning

DoBear hasn’t been notarised by Apple. Only proceed if you trust the source and the software. The installer checks that the download matches the expected checksum. That check does not establish whether an app is safe. See [Apple’s guidance](https://support.apple.com/en-us/102445) or [build from source](#build-from-source).

## First launch

DoBear opens on a welcome page. Click **Set up my season**, or **Look around first** to open it blank. You can also click **Set up later** at any step: DoBear keeps your answers, and **Continue setup** waits in the sidebar.

In setup you choose a season length, describe what you want to get done, shape your goals and milestones, set your working hours and meal breaks, and pick what to block during focus. You can run it again from **Settings › General**.

Setup asks for Calendars, Reminders and Notifications, and you can skip any of them. macOS asks for the rest only when a feature needs it:

| Permission | Why |
|---|---|
| Calendars | Show your calendars next to your plan and write focus blocks to a separate "DoBear" calendar. DoBear only changes your other calendars when you edit one of their events yourself. |
| Reminders | Keep tasks in sync with Apple Reminders (optional). |
| Notifications | Block start reminders and other nudges. Apart from block starts, they come only in your work hours unless you change that. Ordinary updates are grouped and there are at most nine notifications a day. |
| Automation (Apple Notes) | Keep notes in sync with a "DoBear" folder in Apple Notes (optional). |
| Microphone and Speech Recognition | Brain dump: speak your tasks. Speech is turned into text on your Mac (optional). |
| Login Items | Open DoBear when you log in (optional; turn it on in Settings). |

Because the app is signed ad hoc, macOS treats each new version as a new app and asks for these permissions again after an update.

## Coach (optional)

The Coach is off by default. DoBear plans your days with its own rules when the Coach is off.

To turn it on, open **Settings › Coach** and choose one of:

- **Claude Code**: install Claude Code and sign in with your own account.
- **Codex**: install the Codex command-line tool and sign in with your own account.
- **LM Studio**: install LM Studio, load a model and start its local server. Nothing leaves your Mac.

DoBear runs Claude Code and Codex through their own sign-in and stores no API keys. They contact their own services when you use the Coach.

In **What Coach can see** you choose what is shared for goals, tasks, calendar, focus, app activity and journal. The calendar is shared as busy time only by default, app activity and journal are off, and goals, tasks, focus sessions and your DoBear schedule are on until you change them. Private goals, calendars and tags are never sent. With **Ask before sending** on, you see a request before it goes. In a chat, DoBear asks again only when a message would share more than you approved. You can also always allow single actions, such as the weekly summary, and turn that off again in the same settings. Every request is listed in the request history.

Coach can’t go online unless you ask it to. Press **Search the web** in the sharing button beside the message, or write something like “check online”, and Claude Code or Codex can search for that one message. The search can use words from your message and topics from the plan you share. Coach is told to leave out names and calendar details, and it lists the pages it used. LM Studio has no web search.

The Coach only suggests changes. Nothing changes until you press **Keep**, and one undo takes it back.

**Plan today** always uses DoBear’s own rules. **Plan today with Coach** asks the Coach for a plan instead. Under **Coach rules** you can write your own planning rules, such as “No calls after 17:00”. A morning briefing is available and off by default.

## Chrome website blocker

The blocker is a small Chrome extension in the `ChromeExtension` folder of this repository. It is not in the Chrome Web Store.

1. Download the source code from the [Releases page](https://github.com/5parks-stack/dobear/releases) (or clone the repository) and unzip it.
2. In Chrome, open `chrome://extensions` and turn on **Developer mode**.
3. Click **Load unpacked** and choose the `ChromeExtension` folder.
4. In DoBear, open **Settings › Focus & blocking › Browser extension** and click **Pair browser**.
5. Click **DoBear Blocker** in Chrome’s Extensions menu, type the code within two minutes and click **Pair**. Both sides then say **Paired**.
6. Allow Chrome site access for the sites you want to block, and pick a block list in DoBear for a focus session, task or protected time.

If the code expires or five tries fail, click **Pair browser** again. To switch browsers, click **Unpair** in DoBear first.

The extension talks only to DoBear on your own Mac (`127.0.0.1`). It sends the active tab’s site name only while blocking is on, and tells DoBear when you open a blocked site. It never reports incognito tabs.

## Privacy

- Your data stays on your Mac, in `~/Library/Application Support/DoBear/`. You can export it or delete it from **Settings › Data**.
- No account, no server, no analytics and no crash reporting.
- DoBear never goes online by itself. It has no update check. Data only leaves your Mac through something you connect, such as iCloud or an online AI provider.
- The Coach is optional and off by default. DoBear stores no API keys.
- The browser pairing secret is kept in your login Keychain.

## Updates

DoBear does not check for updates or update itself. New versions are posted on the [Releases page](https://github.com/5parks-stack/dobear/releases). To update, quit DoBear and run the [install command](#install) again, or replace `DoBear.app` in Applications yourself. Your data is kept. macOS asks for permissions again after each update (see [First launch](#first-launch)).

## Uninstall

These steps work on any Mac, however you installed DoBear.

To keep your planner, export it first in **Settings › Data**. Then quit DoBear and move `DoBear.app` from Applications to the Bin.

To erase everything from Terminal instead, quit DoBear and run this. It can’t be undone.

```sh
tccutil reset All app.dobear.mac                  # permissions (needs the app still installed)
rm -rf /Applications/DoBear.app
rm -rf ~/Library/Application\ Support/DoBear      # your planner
defaults delete app.dobear.mac                    # window and view settings
```

If you paired Chrome, remove **DoBear Blocker** in `chrome://extensions` and “DoBear extension pairing” in Keychain Access. Delete the DoBear calendar in Apple Calendar if you don’t want its blocks.

## Build from source

You need Xcode 16 or later (Swift 6.0 tools). It was tested with Xcode 27.3.

```sh
git clone https://github.com/5parks-stack/dobear.git
cd dobear
swift build                    # compile
swift test                     # run the tests
sh scripts/build-app.sh        # make build/DoBear.app
sh scripts/package.sh          # make dist/DoBear-1.0.10.zip (universal when full Xcode is installed)
```

Then copy `build/DoBear.app` to Applications and open it.

`build-app.sh` signs with `DOBEAR_SIGN_IDENTITY` if you set it, otherwise with your first "Apple Development" certificate, otherwise ad hoc. A free Apple Development certificate (Xcode › Settings › Accounts) keeps permissions between your own rebuilds.

To change DoBear or fix a problem with an AI coding assistant, open this folder in it: [AGENTS.md](AGENTS.md) tells it how the app works, what it connects to and how to add to it safely.

Other scripts: `scripts/lint.sh` checks for code patterns that caused past bugs. `scripts/make-icon.sh` rebuilds the app icon. `swift run DoBearSnapshots` renders screens with invented sample data into `snapshots/`.

## Feedback

DoBear 1.0 is a beta, so some things may still be rough. Please report anything that looks wrong.

Email [hello@dobear.app](mailto:hello@dobear.app) or [dobearapp@proton.me](mailto:dobearapp@proton.me), or use [GitHub Issues](https://github.com/5parks-stack/dobear/issues) for bugs and ideas. In the app, **Help › Send feedback…** starts an email for you. To report a security problem, see [SECURITY.md](SECURITY.md).

## Licence

DoBear is free to use, for yourself and in your business. You can read the code and change your own copy.

Improvements are welcome through pull requests. See [CONTRIBUTING.md](CONTRIBUTING.md). Publishing or selling a copy, a changed version or anything based on DoBear needs a written agreement first. Email [dobearapp@proton.me](mailto:dobearapp@proton.me).

The licence is the PolyForm Internal Use License 1.0.0 with a few extra permissions. See [LICENSE](LICENSE).

Copyright © 2026 Ayaan G.
