# Print the names of the tests that failed so far in a `swift test` log, one in each line.
# One that goes on after its first problem has failed too.
#
# Usage: LC_ALL=C awk -f scripts/failed-tests.awk LOG
#
# The C locale, because a test may print bytes that aren't valid text.
/exited with unexpected signal code/ { name = "a test process crashed" }
/^[^ ]+ Test run with / || /^[^ ]+ Test case passing / { next }
/^[^ ]+ Test .* (recorded an issue |failed after [0-9])/ {
  name = $0
  sub(/^[^ ]+ Test /, "", name)
  sub(/ (recorded an issue |failed after [0-9]).*$/, "", name)
  sub(/ with [0-9]+ test cases?$/, "", name)
}
name != "" && !(name in seen) { seen[name] = 1; print name }
{ name = "" }
