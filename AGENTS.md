# cmux-kit

- Write documentation, code comments, UI text, and Git commit messages in English. Start commit subjects with an imperative verb.
- Edit source files in this repository and preserve unrelated local changes.
- Keep personal paths, account settings, profiles, and chat history out of Git.

## Local installation

- For changes that affect the running kit, check the implementation and install it locally by default. If the user asks to skip installation, leave the changes in the task worktree. Skip installation for documentation-only changes.
- Check the sidebar with `node --check sidebar/main.js` and the monitor with `./scripts/build-monitor.sh && .local/cmux-monitor --once`.
- All worktrees share one cmux installation. Run `./scripts/install.sh --check` immediately before installing and review the proposed changes, including differences within files touched by the task. If installation could overwrite unrelated edits or another agent's work, stop before installing and tell the user which changes are at risk.
- Run `./scripts/install.sh`, then repeat `./scripts/install.sh --check` to verify the installation. Use `--monitor-only` for all three commands when only the monitor changed.
- Use cmux Computer Use to visually verify the affected interface after installation.

## Commit and push

- Commit only when the user explicitly requests or approves a commit or push for the task. Implementation, preview, and local installation do not authorize a commit.
- A commit request includes merging the task branch into `main` unless the user specifies otherwise. Commit only the task changes, merge from the primary checkout, then verify and clean up as described below.
- Push only when explicitly requested. A push request includes any remaining commit and merge steps above. Commit only pending task changes, skip the merge if `main` already contains the task changes, then push `main` to its upstream unless the user specifies otherwise.

## Agent worktrees

- Before editing, create a separate Git worktree and a dedicated branch for your task. Each agent must work in its own worktree. Keep the primary checkout available for integration.
- After merging, the agent performing the merge must verify that the target branch contains the task changes, then remove the task worktree with `git worktree remove` and delete its local branch with `git branch -d`.
- If the worktree has uncommitted or untracked files, the merge is uncertain, or cleanup fails, preserve the remaining work and report what needs attention. Never force cleanup or remove another agent's active worktree.
