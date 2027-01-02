#!/bin/bash
# DoBear pattern checks. Each check looks for a code pattern that caused a past bug.
#   scripts/lint.sh            report only
#   scripts/lint.sh --strict   exit 1 when any check finds something
set -uo pipefail
cd "$(dirname "$0")/.."
found=0
check() {
  local title="$1" why="$2" hits="$3"
  hits="$(echo "$hits" | grep -v 'lint:ok' || true)"
  [ -z "$hits" ] && return
  found=1
  printf '\n== %s\n   %s\n%s\n' "$title" "$why" "$(echo "$hits" | sed 's/^/   /')"
}
APP=Sources/DoBear

check "Retired product name" "Use DoBear. Mark compatibility lines with legacy-name." \
  "$(grep -rnIE 'OnTrack|ontrack|ONTRACK|onTrack|On Track' Sources Tests ChromeExtension Resources scripts README* Package.swift 2>/dev/null | grep -v 'legacy-name' || true)" # legacy-name

check "Feedback played from a call site" \
  "Completion chimes come from the data change (Feedback.react via CompletionDiff), so no path can forget or double them." \
  "$(grep -rn 'Feedback.play(' $APP | grep -v 'Support/Feedback.swift' || true)"

check "Completion outside Actions" \
  "Views complete things through Actions (one undo step, same cascade and credit everywhere)." \
  "$(grep -rnE '(TaskFlow\.(setDone|toggle|setPartDone)|GoalFlow\.(setMilestone|setGoal)|BlockActions\.setDone)\(' $APP | grep -v 'Support/Actions.swift\|Calendar/CalendarInteractions.swift' || true)"

check "Direct block completion" \
  "Setting completedAt on a block by hand skips the task, cascade, credit and feedback. Use Actions.setDone." \
  "$(grep -rn 'blocks\[[a-z]*\]\.completedAt = ' Sources --include='*.swift' | grep -v 'DoBearPlanner/CompletionFlow.swift\|DoBearSnapshots/' || true)"

check "Hand-built clock times" \
  "Times must follow Settings › Time format. Use TimeFormat (DoBearCore/TimeFormat.swift)." \
  "$(grep -rnE '"(AM|PM)"|% 12 == 0 \? 12|"12[ap]"|\)[ap]"' Sources --include='*.swift' | grep -v 'DoBearCore/TimeFormat.swift\|DoBearSnapshots/' || true)"

check "System calendar" \
  "Use AppCalendar.current (week start from Settings) and AppCalendar.today() (After midnight). Calendar.current ignores both." \
  "$(grep -rnE '(^|[^A-Za-z])Calendar\.current|Calendar = \.current|calendar: \.current\)|isDateInToday' Sources --include='*.swift' | grep -v 'DoBearCore/AppCalendar.swift\|DoBearSnapshots/' || true)"

check "Planner called directly" \
  "Plans go through PlannerService (scope + mode) so work days, rest days and overnight hours are resolved once." \
  "$(grep -rnE 'Planner\.(planDay|replanDay|replanWeek|planWeek|rollover)\(' $APP || true)"

check "Animation outside DS.animation" \
  "Theme.Motion values go through DS.animation so Reduce Motion and the motion setting apply." \
  "$(grep -rn 'Theme.Motion' $APP | grep -v 'DS.animation(\|Self.animation(\|reduceMotion\|Support/MotionKit.swift\|Views/Common/DesignSystem\|OnboardingKit.swift\|\.motion(' || true)"

check "Unmodified keys in menus" \
  "Bare-key menu shortcuts fire while typing unless guarded with TypingKeys (on the same or the line above)." \
  "$(awk '/keyboardShortcut\(.*modifiers: \[\]\)/ && $0 !~ /TypingKeys/ && prev !~ /TypingKeys/ { print FILENAME":"FNR": "$0 } { prev = $0 }' $APP/Views/Shell/RootView.swift || true)"

# The published author name (first name and one initial) may appear only on LICENSE line 1 and the README licence
# line; any other hit of a private term is reported.
author_ok() { grep -vE '^LICENSE:1:Copyright \(C\) [0-9]{4} [A-Z][a-z]+ [A-Z]$|^README\.md:[0-9]+:Copyright © [0-9]{4} [A-Z][a-z]+ [A-Z]\.$' || true; }
check "Personal content in shipping code" \
  "No real person's paths, emails, names or plans in code, samples or AI prompts. Add your own terms with DOBEAR_LINT_PRIVATE_TERMS='name|other'." \
  "$( {
    grep -rnIE "/Users/[A-Za-z]|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.(com|net|org|io|dev|me)\b" Sources Tests scripts ChromeExtension Resources Package.swift *.md .github 2>/dev/null | grep -vE 'example\.com|dobearapp@proton\.me'
    [ -n "${DOBEAR_LINT_PRIVATE_TERMS:-}" ] && grep -rnIiE "$DOBEAR_LINT_PRIVATE_TERMS" --exclude-dir=.build --exclude-dir='.build-*' --exclude-dir=build --exclude-dir=dist --exclude-dir=.git . 2>/dev/null | sed 's|^\./||' | author_ok
  } || true)"

# Scan quoted copy, ignoring Swift identifiers, interpolated expressions, CLI flags and protocol tokens.
check "US spelling or Ask coach" \
  "Use UK English and capitalise Coach." \
  "$(find Sources -name '*.swift' ! -path '*/DoBearSnapshots/*' -exec perl -ne '
    next if /^\s*\/\//;
    while (/"((?:\\.|[^"\\])*)"/g) {
      my $copy = $1;
      $copy =~ s/\\\([^)]*\)//g;
      next if $copy =~ /^--/ || $copy =~ /energizing\|neutral/;
      if ($copy =~ /\b(?:summariz(?:e[ds]?|ing)|organiz(?:e[ds]?|ing|ation)|minimiz(?:e[ds]?|ing)|energiz(?:e[ds]?|ing)|colors?|behaviors?|canceled|canceling|favorites?|customiz(?:e[ds]?|ing))\b/i || $copy =~ /\bAsk coach\b/) {
        print "$ARGV:$.: $_"; last;
      }
    }
    close ARGV if eof;
  ' {} +)"

if [ "$found" = 0 ]; then echo "lint: no findings"; fi
if [ "${1:-}" = "--strict" ] && [ "$found" = 1 ]; then exit 1; fi
exit 0
