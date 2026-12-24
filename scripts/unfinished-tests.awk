# Print how many test runs in a `swift test` log never finished, and the tests
# that were running then. Prints nothing if all of them did, or none started.
#
# Usage: awk -f scripts/unfinished-tests.awk LOG
#
# Each test target is one run in a process of its own. It prints "Test run
# started." and, at its end, "Test run with N tests in M suites passed" or
# "failed". A process that calls exit(0) skips the last line, and `swift test`
# still reports success.
/ Test run started\.$/ { runs++; keep_running(); next }
/ Test run with [0-9]+ tests? .*(passed|failed) after / { finished++; split("", running); next }
# Its cases say when they start, but not when they end.
/^[^ ]+ Test case passing / { next }
/^[^ ]+ Test .* started\.$/ {
  sub(/^[^ ]+ Test /, ""); sub(/ started\.$/, "")
  if (!($0 in running)) order[++started] = $0
  running[$0]++
  next
}
# A test with arguments is "NAME with N test cases" here, but only NAME above.
/^[^ ]+ Test .* (passed|failed|was cancelled) after / {
  sub(/^[^ ]+ Test /, ""); sub(/ (passed|failed|was cancelled) after .*$/, "")
  if (!($0 in running)) sub(/ with [0-9]+ test cases?$/, "")
  if (--running[$0] <= 0) delete running[$0]
}

# Notes the tests that the run before this one left behind.
function keep_running(  i) {
  for (i = 1; i <= started; i++) {
    if (order[i] in running) names = names (names == "" ? "" : ", ") order[i]
    delete running[order[i]]
  }
  started = 0
}

END {
  keep_running()
  if (runs > finished) {
    printf "%d of %d test runs did not finish, so some tests never ran.\n", runs - finished, runs
    if (names != "") print "Still running: " names
  }
}
