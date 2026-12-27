# Print how many test runs in a `swift test` log never finished, and the tests
# that were running then. Prints nothing if all of them did, or none started.
#
# Usage: awk -f scripts/unfinished-tests.awk LOG
#
# Each test target is one run in a process of its own. It prints "Test run
# started." and, at its end, "Test run with N tests in M suites passed" or
# "failed". A process that calls exit(0) skips the last line, and `swift test`
# still reports success.
#
# When run-tests.sh runs several `swift test` at once, their lines are mixed, and
# each begins with the number of its own: "[2]". Without one, all belong together.
{ from = match($0, /^\[[0-9]+\]/) ? substr($0, 1, RLENGTH) : "" }
/ Test run started\.$/ { runs++; keep_running(from); next }
/ Test run with [0-9]+ tests? .*(passed|failed) after / { finished++; forget(from); next }
# Its cases say when they start, but not when they end.
/^[^ ]+ Test case passing / { next }
/^[^ ]+ Test .* started\.$/ {
  sub(/^[^ ]+ Test /, ""); sub(/ started\.$/, "")
  if (!((from, $0) in running)) { order[++started] = $0; source[started] = from }
  running[from, $0]++
  next
}
# A test with arguments is "NAME with N test cases" here, but only NAME above.
/^[^ ]+ Test .* (passed|failed|was cancelled) after / {
  sub(/^[^ ]+ Test /, ""); sub(/ (passed|failed|was cancelled) after .*$/, "")
  if (!((from, $0) in running)) sub(/ with [0-9]+ test cases?$/, "")
  if (--running[from, $0] <= 0) delete running[from, $0]
}

# Notes the tests that the run before this one left behind.
function keep_running(from,  i) {
  for (i = 1; i <= started; i++) {
    if (source[i] != from || !((from, order[i]) in running)) continue
    add(order[i])
    delete running[from, order[i]]
  }
}
function add(name) { names = names (names == "" ? "" : ", ") name }
function forget(from,  i) {
  for (i = 1; i <= started; i++) if (source[i] == from) delete running[from, order[i]]
}

END {
  for (i = 1; i <= started; i++) if ((source[i], order[i]) in running) add(order[i])
  if (runs > finished) {
    printf "%d of %d test runs did not finish, so some tests never ran.\n", runs - finished, runs
    if (names != "") print "Still running: " names
  }
}
