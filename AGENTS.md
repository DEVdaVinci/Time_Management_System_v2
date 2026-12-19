# Development workflow

The integration branch is `codex` (lowercase). The owner alone controls `main`. Never check out, commit, push, merge, rebase, reset or target a pull request at `main`. Only the owner promotes a tested revision from `codex` to `main`.

1. Check the working tree and fetch the latest `origin/codex`. Start each feature, experiment, fix or documentation change on a fresh branch such as `feature/daily-log`, `experiment/offline-speech`, `fix/break-resume` or `docs/delivery-workflow`. Use isolated worktrees for simultaneous writers. Assign one owner per shared file and database migration.
2. Keep related edits together. Keep personal logs, private source notes, credentials, build caches and signing keys outside Git and Docker build contexts. Use synthetic test data.
3. Follow the [delivery plan](DELIVERY.md). Verify affected behavior and review the diff. Record tests, limitations and recovery steps. Report device-dependent behavior separately from desktop checks.
4. Push the named topic branch explicitly. Open the pull request with base `codex` and verify its base, head and changed files. Use a draft while work is incomplete. Resolve conflicts against updated `codex` and rerun affected checks. Never force-push shared branches.
5. Prefer a pull request. The owner also permits a verified fast-forward push of completed work to `codex` when pull request creation is unavailable and repository rules allow it. Preserve all remote commits. Keep the integration branch releasable. Fix regressions through another topic branch and pull request.

During active development give progress reports every 15 minutes, or hourly during designated overnight work. Include demonstrated behavior, checks, blockers, current assignments and next checkpoint. Surface important failures promptly.
