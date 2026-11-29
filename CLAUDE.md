### Release to master

Promote the work on `develop` to `master`. `master` only ever fast-forwards from `develop`,
so this never creates a merge commit; abort if the rebase reports anything other than a
fast-forward (it means `master` has commits `develop` doesn't).

```shell
git fetch origin
git checkout master
git status -sb          # confirm master is up to date with origin/master
git rebase develop      # fast-forward master onto develop
git push origin master
git checkout develop    # end back on the working branch
```
