# Changelog

## 1.0.10 (2027-01)

- Fixed: “Move to next free time” could put two blocks on top of each other when one of them could not move. It also now says when something lands after its due date.
- Fixed: repeating practice could still be planned after its goal or season had ended.
- Fixed: a task part ticked late counted on the day you ticked it. It now counts on the day it was booked, as whole tasks do.
- Fixed: a habit you had already ticked, or were resting from, could still remind you that day.
- Fixed: coming back to setup on the last day of a season could plan past its end.
- Fixed: a note that Apple Notes lists twice could be added twice.
- Fixed: after you took away access to Reminders, Settings still showed your old lists.
- Fixed: a damaged planner file holding the same goal twice could make DoBear quit.

## 1.0.9 (2026-12)

- Fixed: if Apple Notes was slow to answer, or you quit during a sync, a new note could appear twice. It is now recognised as the same note.
- Fixed: with the cursor resting in a task’s title, description or tags, a change made in Reminders or another window could be put back to the old version when you closed the task.
- Fixed: closing the “done so far” box without typing could reopen a task you had ticked meanwhile.
- Fixed: in setup, “Start season” could stop working if you switched mealtimes off, left setup and switched them on again in Settings.

## 1.0.8 (2026-12)

- Fixed: text you had typed could be lost when its window or page closed: a quick note, “Why this goal”, a weight or percentage, and a website in the focus block list. It is now kept.
- Fixed: undo could change things behind a form you had not saved yet. It now stays inside that form.
- Fixed: cards that open by themselves could take the keyboard while you were typing. The missed work review now waits until you have finished.
- Fixed: Escape now closes the focus result card and the break cards.
- Fixed: Today, the calendar and Insights were slow in a planner with years of use.
- Fixed: a change made while Reminders or Notes was still syncing could wait for the next sync. It now goes straight after.
- Fixed: moving a block could count its reminder twice towards the day’s alerts, and a deleted habit could still remind you.
- Fixed: “Move to next free time” could move blocks you had already ticked.
- Fixed: focus sessions that overlapped were counted twice in Insights and season reviews, and charts could count minutes from outside their dates.
- Fixed: goals, exams and milestones from finished seasons, or from goals you had finished, archived or deleted, could still show on Today, in search or in the weekly review.
- Fixed: season progress could start counting before the season did.
- Fixed: saving a habit could clear ticks made while it was open, and cancelling a goal edit could undo newer changes to its tasks.
- Fixed: in setup, habits and hours were lost if you switched them off and on again, and a commitment could lose its new name when its days changed.
- Fixed: “Draft tasks” in Coach closed with nothing if Coach was still answering. It now waits for the reply.
- Fixed: with no work days set, the calendar’s work week was empty. It now shows the whole week.
- Fixed: the desktop bear could jump when dropped at the edge of the screen.

## 1.0.7 (2026-12)

- Fixed: near the end of a month, or while the calendar showed another month, DoBear had not loaded all of the next two weeks’ events. “Move to next free time” could land on a meeting, and Upcoming could leave events out.
- Fixed: after you travelled to another time zone, reminders already waiting could show the old time and events could be out of date.
- Fixed: a milestone, topic, exam, task part or blocked website still in its field when you saved or closed was lost. So were the “Learned” and “Shipped” lines.
- Fixed: editing a goal marked private only in Coach’s settings could open it to Coach.
- Fixed: a task with a private tag could go to Reminders if its capitals differed from the ones in Settings.
- Fixed: the daily review’s “Already booked” list showed the names of private events. It now says Busy.
- Fixed: undoing a change to a task could put back an older title, note or due date after you had edited it in Reminders.
- Fixed: goal progress such as 2.5 of 10 km showed as 2, and some units were given a second s.
- Fixed: time asleep could count towards the app in front if a focus session ended before the Mac woke.
- Fixed: an old habit button could clear ticks and rest days added since.
- Fixed: the journal could leave out focus time from a session that ran over more than one midnight.
- Fixed: with different hours on some days, a task could show as overdue on one screen and not on another late at night.

## 1.0.6 (2026-12)

- Fixed: notes typed just before you left a note or quit DoBear could be lost. They are now kept.
- Fixed: a note, or a task’s notes, changed in one place could be put back to its older words by another window or card that was still open.
- Fixed: a review you closed before saving lost what you had typed. It is still there when you open it again. An unsigned season letter is kept as a draft.
- Fixed: opening a planner file with an impossible number or date in it could crash or freeze DoBear.
- Fixed: after you travelled to another time zone, due dates and other whole days could move to the day before.
- Fixed: between midnight and the end of a late work day, finished tasks, habits, the daily review and “Move to tomorrow” could use the wrong day.
- Fixed: protected time could not run up to midnight or past it.
- Fixed: setup could lose a renamed season when you went back, and showed an exam date you had not set.
- Fixed: quick capture misread evening times and “in 2 hours”, and could change web addresses and brackets.
- Fixed: taking the date off a repeating reminder could stop Reminders from syncing.
- Fixed: undoing a change could break a block’s link to Apple Calendar and leave a second copy there.
- Fixed: marking an either/or task partly done, or reopening one, could lose its other choice or its finished parts.
- Fixed: restarting a paused Pomodoro round showed the wrong time left.
- Fixed: a blocked app that was slow to open could stay in front.
- Fixed: the focus sound went silent for the rest of a session when headphones were connected or unplugged.
- Fixed: something you asked Coach while it was still answering was dropped. It now waits its turn, and Undo takes back all the tasks Coach added at once.
- Fixed: a task dropped on Today could land on top of a meeting that was already on.
- Fixed: Insights showed “this week” for other weeks, and a forecast for seasons that had ended.

## 1.0.5 (2026-12)

- Fixed: with Apple Notes sync on, symbols such as &, quotes and web links in a note could be garbled, and lines could gain blank ones between them. Notes that were changed this way are put right from Apple Notes at the next sync, unless you have edited them since.
- Fixed: words typed while a note was being copied to Apple Notes for the first time could end up in a second copy of the note.
- Fixed: undoing an edit to a synced note could make a second copy in Apple Notes.
- Fixed: an incomplete answer from Apple Notes could look like you had deleted notes. That sync now stops instead.
- Fixed: ticking a part of a task could wipe notes you had added to it in Reminders.
- Fixed: a reminder you copied in Reminders could take over another task’s link.
- Fixed: changes made while a Reminders list was read-only were not sent once you could edit it again.
- Fixed: a block you moved could appear twice in Apple Calendar after Calendar had reset its events.
- Fixed: if DoBear could not make its own calendar, it could use your default one. It now asks you to pick.
- Fixed: after you quit DoBear, Chrome could keep sites blocked until the focus session’s planned end. They now come back within a few minutes. Locked sessions still hold.
- Fixed: time your Mac spent asleep could count as time in the app you had open.
- Fixed: Coach could propose removing, pinning or deleting something you had told it not to.
- Fixed: when you named a day and an evening time, Coach could propose that time on another day.
- Fixed: Coach could book over a block it was not allowed to remove.

## 1.0.4 (2026-12)

- Fixed: an older planner with an extremely large goal number could crash DoBear when it opened.
- Fixed: ticking a habit you do a few times a week could finish every session left that week. It now finishes one, and clearing the tick leaves other days alone.
- Fixed: archiving a private goal could copy its tasks to Apple Reminders. They now stay out. Tasks already copied are not removed.
- Fixed: after you erased your planner, reminders, notes, meetings or a running focus session from the old one could come back.
- Fixed: if you erased your planner but kept its calendar events, reconnecting Apple Calendar could delete them.
- Fixed: the warning that your changes could not be saved could disappear too early.
- Fixed: a date suggestion you had not kept yet could still move a date you had since fixed or changed.
- Fixed: a Coach change could put a task in a list you had since deleted.
- Fixed: a task open in two windows could get its old condition back.
- Fixed: notes and journal entries no longer link to deleted tasks and goals. The links return if you restore them.
- Fixed: a done block of a deleted task could come back as open work when you unticked it, until you reopened DoBear.
- Fixed: quick capture could read part of a code, or a tag such as #30m, as a time or length.
- Fixed: if your Mac’s clock went back, an interrupted focus session could end before it started.

## 1.0.3 (2026-12)

- Fixed: moving a DoBear block in Apple Calendar did not move it in DoBear. It does now.
- Fixed: a block moved in DoBear while Apple Calendar refused the change is now sent again.
- Fixed: changes in Reminders arrive within seconds, where they could take three minutes. Finished tasks with parts are no longer rewritten on every sync.
- Fixed: meetings you declined, and cancelled ones, no longer take up planning time.
- Fixed: when your Mac slept past the end of a focus session, the sleep counted as focus.
- Fixed: a block you deleted, planned again at the same time, showed twice when you dragged it and could not be deleted.
- Fixed: Replan missed work automatically could move evening plans you had not missed. It now moves only what was missed.
- Fixed: undoing a plan could also undo privacy and work settings you had changed since.
- Fixed: with DoBear open twice, one copy could overwrite the other’s newer changes. It now says so and saves nothing over them.
- Fixed: Start fresh stops if your latest changes could not be saved first.
- Fixed: habit reminders follow a habit changed by the Coach or by undo.
- Fixed: numbers such as 1,500 or 72,5 are read the way your region writes them, and a very long number can no longer crash DoBear.
- Fixed: dates, habits and streaks where the clocks change at midnight, and planning around meals on night shifts.
- Fixed: editing an all-day event could add a day to it in Apple Calendar, and giving it a time did not work.
- Fixed: a task due on a day, with no time, was due at midnight in Reminders. It is now due that day.
- Fixed: on a Mac set to the Thai, Japanese or Hijri calendar, due dates reached Reminders centuries away, and dates read half in another language on a Mac not set to English.
- Fixed: locking a synced note in Apple Notes could empty it in DoBear. A locked note is now left alone.
- Fixed: quick capture read “Jan 5”, typed in December, as last January, “1.5 hours” as 5 hours, and “due tomorrow 5pm” as today. It also reads “5 Jan”, “by Friday”, “5.30pm” and “12-1pm” now.
- Fixed: calendar events go as soon as you withdraw calendar access.
- Fixed: the Coach refuses a change that names two different items.
- Fixed: New goal and New habit keep their heading while you type, and clicking Coach rules in Settings opens it.

## 1.0.2 (2026-12)

- Fixed: a new event added after 11 pm was booked at midnight at the start of today. It now goes to tomorrow.
- Fixed: Plan next week, in the weekly review, left out tasks you missed. They now get a new time that week.
- Fixed: a goal set to a number of sessions a week could get several of its tasks on one day. They are now on different days where there is room.
- Fixed: Plan next week no longer shows tonight’s habits as not placed.

## 1.0.1 (2026-12)

- Fixed: a new calendar event could end later than it should. Dragging out 13:00 to 14:00 now gives exactly that, and a new event is one hour long.
- Fixed: **Edit time** on a suggested plan could open at the current time. It now opens at the suggested time.

## 1.0 (2026-12)

First public release, in beta.

- Seasons, goals, milestones and tasks that turn into time blocks on your calendar.
- Today, Calendar (day, 3 days, week, month), Goals, Tasks, Notes, Habits, Journal and Insights.
- Pictures to share from Insights: your focus clock and your season’s climb.
- An optional profile picture in Settings › General, kept only in your planner.
- A welcome page, and setup that walks you through your first season with starter plans. You can leave it at any step and continue later. With the Coach on, it asks once before sending.
- Goal status with a short reason, such as “50% done, 62% expected”.
- Planner preferences: working days, different hours per day, deep-work time, buffers and late-night hours.
- Plans avoid lunch and dinner. You can change the times or turn this off.
- Show and Keep busy settings for each calendar, and a question about whether an all-day event is work-free.
- **Any follow-ups?** on Today after an event ends, to add tasks linked to it. Off until you switch it on for a calendar.
- Focus sessions with app blocking (Off, Soft, Hard) and a timer in the menu bar.
- **Unlock for 5 min** on a blocked app unlocks it and opens it.
- A desktop bear that sits with you during focus sessions. It shows your progress, holds the timer and reacts when you open something blocked. It can be turned off.
- A Block ended card with Didn’t start, Keep going, Start next and Done.
- Coach can add milestones and support areas, add things to them, and change the dates, weights and names of milestones you have.
- Bookings you missed show in Overdue, marked with the time you missed, until you tick, move or rebook them.
- Unscheduled on Today puts the most pressing work first and includes work you missed. Untick **Missed** to hide it.
- Missed several tasks? The card names them, and Replan all finds new times for them in one go. You check the plan first.
- Click a task’s name on Today, a goal or your journal to open it in Tasks.
- If your Mac runs out of space, DoBear tells you it can’t save, keeps trying, and lets you save a copy elsewhere before you quit.
- Add 10 min breaks when you review a plan for today. It leaves time between tasks and around what is already booked.
- A check on focus sessions that were interrupted, so you decide how much time counts.
- Reminders only in work hours by default, apart from block starts. Updates are grouped, with at most nine notifications a day.
- Chrome website blocker with code pairing to the app.
- Daily and weekly reviews, a season letter and a season recap.
- The daily review has two steps: Today, where you can tick anything you finished, and Tomorrow, where you pick its Top Thing and plan it.
- The weekly review has the same two steps: This week, with what got done and what didn’t, and Next week, where you plan it.
- Buttons share one size, shape and colour across the app, so they are easy to see and to click.
- Next week fills up to each goal’s weekly hours, at the times you chose. Tell the weekly review it was too much and DoBear lightens the next one.
- Sync with Apple Calendar, Reminders and Notes.
- Optional Coach through Claude Code, Codex or LM Studio, off by default, with sharing controls and a preview before sending.
- Type / in the Coach chat for every command, such as `/plan-week` or `/break-down-task`. Add words after it to be specific.
- Settings › Help & support: the latest download, email support, install help, guides and our pages.
- Replan after a bad week or weeks away: work that is still due comes first and makes room for itself, then goals, then recent errands. No day is overfilled, nothing is booked after its due date, and work missed over a week ago goes back to your list. Clear whole days by hand and Replan offers that work new time. Tell the Coach you’re behind and it does the same.
- Ask the Coach in plain words to add, move, resize, finish or remove work. Every change is checked and waits for Keep.
- Coach pins bookings that can’t move, such as an appointment or an exam, and says so. When it isn’t sure, it leaves them unpinned and asks. You can also ask it to pin or unpin one.
- Let Coach search the web for one message: press Search the web, or say “check online”. It names the pages it used. Off otherwise, and not available with LM Studio. A match or concert it finds can go on your calendar at its real time, pinned.
- Works offline. DoBear never goes online by itself and has no update check.
- A “Not doing this season” list, checked in the weekly review.
- A feedback email link.
- Every button that uses AI says so, such as “Plan week with Coach”. The plain ones, such as “Plan week”, use DoBear’s own rules.
- Put tasks in the order you want in **Plan today** with the arrows.
- Plan today with Coach, your own Coach rules and an optional morning briefing.
- Universal app (Apple Silicon and Intel), signed ad hoc and not notarised.
