#!/usr/bin/env bash
# Calendar Phase 1 check: JSCalendar format, real time zones, private
# schedules, overlap warning, tasks, free/busy + suggested times.
# Needs PASSWORD, KC_CLIENT_SECRET exported; jq; server running the new code.
# U1 owns the test calendar, U2 is the viewer / the person asking for free times.
set -u
BASE=${BASE:-http://localhost:4000}
KC=${KC:-http://przma-dev-keycloak:8080/realms/przma/protocol/openid-connect/token}
KC_CLIENT_ID=${KC_CLIENT_ID:-przma-app}
U1=${U1:-pz_basic7}; U2=${U2:-pz_basic9}
PASS=0; FAIL=0; SKIP=0
: "${PASSWORD:?set PASSWORD first}"; : "${KC_CLIENT_SECRET:?set KC_CLIENT_SECRET first}"
ok() { PASS=$((PASS+1)); printf '\033[32m  PASS  %s\033[0m\n' "$*"; }
bad() { FAIL=$((FAIL+1)); printf '\033[31m  FAIL  %s\033[0m\n' "$*"; }
skip() { SKIP=$((SKIP+1)); printf '\033[33m  SKIP  %s\033[0m\n' "$*"; }
check() { if echo "$2" | jq -e "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1"; echo "        got: $(echo "$2" | head -c 400)"; fi; }
tok() { curl -s -X POST "$KC" -d client_id="$KC_CLIENT_ID" -d client_secret="$KC_CLIENT_SECRET" -d grant_type=password -d "username=$1" -d "password=$PASSWORD" | jq -r '.access_token // empty'; }
gql() { curl -s "$BASE/api/graphql" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "$(jq -n --arg q "$2" '{query:$q}')"; }
# business-plan features (free/busy) answer scope_denied on other plans
plan_locked() { echo "$1" | jq -e '(.errors[0].message // "") | test("scope_denied|feature|plan")' >/dev/null 2>&1; }

D1="did:przma:$U1"; D2="did:przma:$U2"
T1=$(tok "$U1"); T2=$(tok "$U2")
[ ${#T1} -gt 500 ] && [ ${#T2} -gt 500 ] && ok "tokens for $U1 and $U2" || { bad "login failed"; exit 1; }
S=$(date +%H%M%S)
EV='eventId type kind title start timeZone duration showWithoutTime occurrenceStart occurrenceEnd recurrenceId alerts privacy freeBusyStatus isMasked description sequence excludedOccurrences jscalendar'

echo "== 1. Real time zones =="
r=$(gql "$T1" '{ timeZones }')
check "timeZones lists America/New_York" "$r" '.data.timeZones | index("America/New_York") != null'
r=$(gql "$T1" 'mutation { createCalendar(name: "Bad zone", timezone: "Mars/Base") { calendarId } }')
check "unknown zone refused (invalid_time_zone)" "$r" '.errors[0].message == "invalid_time_zone"'
r=$(gql "$T1" "mutation { createCalendar(name: \"Phase1 NY $S\", timezone: \"America/New_York\") { calendarId timezone } }")
CAL=$(echo "$r" | jq -r '.data.createCalendar.calendarId // empty')
check "calendar in America/New_York created" "$r" '.data.createCalendar.timezone == "America/New_York"'

echo "== 2. JSCalendar format =="
r=$(gql "$T1" "mutation { createEvent(calendarId: \"$CAL\", input: {title: \"Standup\", start: \"2027-03-01T10:00:00\", duration: \"PT30M\", recurrenceRules: [{frequency: \"weekly\", byDay: [\"mo\"]}], alerts: [\"-PT15M\"]}) { $EV recurrenceRules { frequency byDay } } }")
STAND=$(echo "$r" | jq -r '.data.createEvent.eventId // empty')
check "schedule saved as JSCalendar Event (start, timeZone, duration)" "$r" '.data.createEvent | .type == "Event" and .start == "2027-03-01T10:00:00" and .timeZone == "America/New_York" and .duration == "PT30M"'
check "jscalendar object has @type, recurrenceRules and alerts" "$r" '.data.createEvent.jscalendar | .["@type"] == "Event" and .recurrenceRules[0].frequency == "weekly" and (.alerts | length) == 1'
check "occurrenceStart carries the New York offset" "$r" '.data.createEvent.occurrenceStart == "2027-03-01T10:00:00-05:00"'
r=$(gql "$T1" "{ calendarEvents(calendarId: \"$CAL\", from: \"2027-03-01T00:00:00-05:00\", to: \"2027-03-23T00:00:00-04:00\") { eventId occurrenceStart } }")
check "stays at 10:00 New York after daylight saving starts (14 Mar 2027)" "$r" '[.data.calendarEvents[].occurrenceStart] == ["2027-03-01T10:00:00-05:00","2027-03-08T10:00:00-05:00","2027-03-15T10:00:00-04:00","2027-03-22T10:00:00-04:00"]'
r=$(gql "$T1" "mutation { createEvent(calendarId: \"$CAL\", input: {title: \"x\", start: \"2027-03-01T10:00:00\", duration: \"1 hour\"}) { eventId } }")
check "bad duration refused (invalid_duration)" "$r" '.errors[0].message == "invalid_duration"'
r=$(gql "$T1" "mutation { createEvent(calendarId: \"$CAL\", input: {title: \"x\", start: \"2027-03-01T10:00:00+05:30\"}) { eventId } }")
check "start with an offset refused (invalid_local_time)" "$r" '.errors[0].message == "invalid_local_time"'
r=$(gql "$T1" "mutation { skipOccurrence(calendarId: \"$CAL\", eventId: \"$STAND\", occurrenceStart: \"2027-03-08T10:00:00\") }")
check "skip one occurrence by its recurrenceId" "$r" '.data.skipOccurrence == true'
r=$(gql "$T1" "mutation { updateEvent(calendarId: \"$CAL\", eventId: \"$STAND\", input: {title: \"Daily standup\", duration: \"PT45M\"}) { $EV } }")
check "update keeps JSCalendar shape (sequence up, skipped date kept)" "$r" '.data.updateEvent | .title == "Daily standup" and .duration == "PT45M" and .sequence >= 2 and (.excludedOccurrences | index("2027-03-08T10:00:00") != null)'

echo "== 3. Private schedules =="
r=$(gql "$T1" "mutation { createEvent(calendarId: \"$CAL\", input: {title: \"Doctor\", start: \"2027-03-02T16:00:00\", privacy: \"private\", description: \"Check-up\"}) { eventId privacy } }")
DOC=$(echo "$r" | jq -r '.data.createEvent.eventId // empty')
check "private schedule created" "$r" '.data.createEvent.privacy == "private"'
r=$(gql "$T1" "mutation { shareCalendarWithUser(calendarId: \"$CAL\", userDid: \"$D2\", role: \"viewer\") { role } }")
check "calendar shared with $U2 as viewer" "$r" '.data.shareCalendarWithUser.role == "viewer"'
r=$(gql "$T2" "{ calendarEvent(calendarId: \"$CAL\", eventId: \"$DOC\") { title isMasked description occurrenceStart } }")
check "$U2 (viewer) sees only Busy + the time" "$r" '.data.calendarEvent | .title == "Busy" and .isMasked == true and .description == null and .occurrenceStart == "2027-03-02T16:00:00-05:00"'
r=$(gql "$T2" "{ eventInvites(calendarId: \"$CAL\", eventId: \"$DOC\") { inviteeDid } }")
check "$U2 cannot read the guest list of a private schedule" "$r" '.data.eventInvites == []'
r=$(gql "$T1" "{ calendarEvent(calendarId: \"$CAL\", eventId: \"$DOC\") { title isMasked description } }")
check "$U1 (owner) sees everything" "$r" '.data.calendarEvent | .title == "Doctor" and .isMasked == false and .description == "Check-up"'

echo "== 4. Overlap warning =="
r=$(gql "$T1" '{ checkConflicts(start: "2027-03-02T16:30:00-05:00", end: "2027-03-02T17:30:00-05:00") { title } }')
check "clash with Doctor found" "$r" '[.data.checkConflicts[].title] | index("Doctor") != null'
r=$(gql "$T1" "{ checkConflicts(start: \"2027-03-02T16:30:00-05:00\", end: \"2027-03-02T17:30:00-05:00\", excludeEventId: \"$DOC\") { title } }")
check "the schedule being edited is not a clash with itself" "$r" '[.data.checkConflicts[].title] | index("Doctor") == null'

echo "== 5. Tasks =="
r=$(gql "$T1" "mutation { createEvent(calendarId: \"$CAL\", input: {type: \"Task\", title: \"Pay rent $S\", due: \"2027-03-03T18:00:00\", alerts: [\"-P1D\"]}) { eventId kind progress freeBusyStatus alerts } }")
TASK=$(echo "$r" | jq -r '.data.createEvent.eventId // empty')
check "task with due date (needs-action, does not block time)" "$r" '.data.createEvent | .kind == "task" and .progress == "needs-action" and .freeBusyStatus == "free" and .alerts == ["-P1D"]'
r=$(gql "$T1" '{ myTasks(from: "2027-03-01T00:00:00-05:00", to: "2027-03-10T00:00:00-05:00") { eventId } }')
check "myTasks lists it as open" "$r" "[.data.myTasks[].eventId] | index(\"$TASK\") != null"
r=$(gql "$T1" "mutation { completeTask(calendarId: \"$CAL\", eventId: \"$TASK\") { progress } }")
check "completeTask -> completed" "$r" '.data.completeTask.progress == "completed"'
r=$(gql "$T1" '{ myTasks(from: "2027-03-01T00:00:00-05:00", to: "2027-03-10T00:00:00-05:00", status: "done") { eventId } }')
check "myTasks(status: done) lists it" "$r" "[.data.myTasks[].eventId] | index(\"$TASK\") != null"
r=$(gql "$T1" "mutation { reopenTask(calendarId: \"$CAL\", eventId: \"$TASK\") { progress } }")
check "reopenTask -> needs-action" "$r" '.data.reopenTask.progress == "needs-action"'
r=$(gql "$T1" "mutation { completeTask(calendarId: \"$CAL\", eventId: \"$STAND\") { progress } }")
check "an event cannot be completed (not_a_task)" "$r" '.errors[0].message == "not_a_task"'

echo "== 6. Free/busy + suggested times =="
gql "$T1" "mutation { addContactByNickname(nickname: \"$U2\") { contactDid } }" >/dev/null
r=$(gql "$T2" "{ freeBusy(userDids: [\"$D1\"], from: \"2027-03-01T00:00:00-05:00\", to: \"2027-03-03T00:00:00-05:00\") { did visible busy { start end } } }")
if plan_locked "$r"; then
  skip "freeBusy needs the business plan (calendar.business) — $(echo "$r" | jq -r '.errors[0].message')"
else
  check "$U2 sees $U1's busy times (no titles) — $U1 has $U2 as a contact" "$r" '.data.freeBusy[0].visible == true and (.data.freeBusy[0].busy | length) >= 2'
fi
r=$(gql "$T2" "{ commonFreeSlots(userDids: [\"$D1\"], from: \"2027-03-01T00:00:00-05:00\", to: \"2027-03-02T00:00:00-05:00\", durationMinutes: 60, timeZone: \"America/New_York\", limit: 5) { slots { start end } hidden } }")
if plan_locked "$r"; then
  skip "commonFreeSlots needs the business plan (calendar.business)"
else
  check "suggested 1-hour slots avoid the 10:00-10:45 standup" "$r" '[.data.commonFreeSlots.slots[].start] | (index("2027-03-01T09:00:00-05:00") != null) and (index("2027-03-01T10:00:00-05:00") == null) and (index("2027-03-01T10:30:00-05:00") == null)'
fi

echo "== clean-up =="
for E in $STAND $DOC $TASK; do gql "$T1" "mutation { cancelEvent(calendarId: \"$CAL\", eventId: \"$E\") }" >/dev/null; done
r=$(gql "$T1" "mutation { archiveCalendar(calendarId: \"$CAL\") }")
check "test calendar archived" "$r" '.data.archiveCalendar == true'

printf '\n\033[1m== CALENDAR PHASE 1 CHECK: %d passed, %d failed, %d skipped ==\033[0m\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ]
