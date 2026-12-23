# cmux-kit

- Write documentation, code comments, UI text, and Git commit messages in English. Start commit subjects with an imperative verb.
- Edit source files in this repository. Run `./scripts/install.sh --check` before installing and preserve any unrelated local changes.
- Check the sidebar with `node --check sidebar/main.js` and the monitor with `./scripts/build-monitor.sh && .local/cmux-monitor --once`.
- Use cmux Computer Use for visual verification of the cmux interface.
- Run `./scripts/install.sh --check` again after installation.
- Commit only when the user explicitly requests or approves a Git commit for the changes in question. Permission to implement, preview, apply, or install changes does not authorize a commit. Leave unrelated changes out of the commit.
- Keep personal paths, account settings, profiles, and chat history out of Git.

## Agent worktrees

- Before editing, create a separate Git worktree and a dedicated branch for your task. Each agent must work in its own worktree. Keep the primary checkout available for integration.
- After merging, the agent performing the merge must verify that the target branch contains the task changes, then remove the task worktree with `git worktree remove` and delete its local branch with `git branch -d`.
- If the worktree has uncommitted or untracked files, the merge is uncertain, or cleanup fails, preserve the remaining work and report what needs attention. Never force cleanup or remove another agent's active worktree.
