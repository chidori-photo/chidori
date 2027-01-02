## What behavior

<!-- One sentence describing the behavior. If the title needs "and", split the pull request. -->

## Why

<!-- The problem, decision or issue this solves. -->

## Checks

- [ ] The checks I ran passed on the latest commit, such as `just check` (quote the result below)
- [ ] Data lane (label `behavior`): the first commit is a `test:` commit that fails at run time, and an independent adversarial review is done (note fixed and rejected findings)
- [ ] Fast lane (label `fast-lane`): no file in `scripts/critical-paths.txt` is changed, and the main session read the diff and looked at the result
- [ ] Docs, invariants and decisions updated where behavior changed
- [ ] No NAS server/share names, mount paths, file names, manifests, thumbnails or library content statistics are included
