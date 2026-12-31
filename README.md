# Editsum

Editsum is a planned macOS video editor. Its timeline and terminal commands will
edit the same local project. This first layer adds the review workflow, not the app.

## Planned editing flow

- **Project:** The [bundled Python CLI](https://github.com/ahmedg10/editsum/issues/3)
  will write edits to a revisioned `project.v2` in the local project folder.
  A stale edit must not overwrite a newer revision.
- **Preview:** The [SwiftUI timeline](https://github.com/ahmedg10/editsum/issues/6)
  will send changes through the CLI and use AVPlayer to preview the same
  revision without modifying the source media.
- **Export:** FFmpeg will write a new movie only when you explicitly request an export.

## Contribution workflow

Start with a [GitHub issue](https://github.com/ahmedg10/editsum/issues). Ask for
missing acceptance criteria, then split the work into small, reviewable PRs.
For dependent changes, use `p-stack <issue URLs in dependency order>` in Copilot
chat to invoke the built-in `pr-stack` workflow.

The [repository instructions](AGENTS.md) require Ponytail in full mode on every
change, review and PR. Emil Kowalski's guidance applies only to UI and motion.
The [PR template](.github/PULL_REQUEST_TEMPLATE.md) records the issue,
architecture impact, sanitized screenshot, checks and remaining risk.

Before each push, ask a separate read-only agent to review the exact commits
and evidence. Stop on **Block**. The [opt-in Git hook](.githooks/pre-push)
checks the verdict against the fetched base, local HEAD and outgoing commit.
It cannot authenticate a reviewer or prove tests ran. It installs nothing and
calls no review service. Run `sh tests/pre-push.sh` to exercise the hook against
a disposable local remote.

[MIT license](LICENSE)
