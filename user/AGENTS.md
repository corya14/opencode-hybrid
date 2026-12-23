<!-- opencode-hybrid:scratch:begin -->
# Scratch space

Temporary artifacts — drafts, fixtures, intermediates, throwaway notes — go
in one local `.scratch/` directory rather than scattered through the tree:
at the workspace root outside Git, at the Git repository root inside Git.
In Git, add `/.scratch/` to the file `git rev-parse --git-path info/exclude`
names — creating that file if needed — but only when `.scratch/` is not
already ignored (check with `git check-ignore`) and nothing beneath it is
tracked; never touch the tracked `.gitignore`. At task end the primary
cleans up only its own scratch — items already in `.scratch/` or belonging
to another task are left alone — removes what is spent, keeps anything
potentially useful, and tells the user what was kept and where
(`.scratch/`), asking whether to remove the kept items too.
<!-- opencode-hybrid:scratch:end -->
