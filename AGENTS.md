# Working in Editsum

These instructions apply only to this repository. Use or open a GitHub issue
before starting work. If scope or acceptance criteria are missing, ask the
requester before implementing. Split distinct outcomes into separate PRs.

- For every change, review and PR, load [Ponytail](https://github.com/DietrichGebert/ponytail/blob/c01848810e995f356b91dfcf5d1d24fa8c5dda67/skills/ponytail/SKILL.md)
  in **full** mode. If unavailable, apply the same rubric: trace affected callers,
  reuse existing code or platform features, keep modules small, preserve error
  handling and add a focused check for new behavior. End with skipped work and risk.
- Only for UI or motion, use Emil's [design guidance](https://github.com/emilkowalski/skills/blob/3ee2f065beba5b627beba0217d79d17b9c2a8423/skills/emil-design-eng/SKILL.md)
  and [motion review](https://github.com/emilkowalski/skills/blob/3ee2f065beba5b627beba0217d79d17b9c2a8423/skills/improve-animations/REVIEW.md).
  Keep keyboard actions immediate, justify motion, let users interrupt it and
  respect Reduce Motion. No global skill installation is required.

## p-stack

On `p-stack <ordered issue URLs>`, invoke the built-in `pr-stack` skill.
Plan bottom to top. Use one session, branch and app-native PR per layer.
Target `main` first; only after each parent is reviewed, pushed and opened,
start its child from that branch and target it. Verify the chain before
registering the stack. Keep independent PRs separate. Do not merge by default.

## Before every push

1. Commit the layer. Fetch its PR base (`git fetch origin main` for the bottom
   layer). Record both full IDs with `git rev-parse origin/main HEAD`; substitute
   the parent branch for `main` on higher layers. Require a clean worktree.
2. Inspect the outgoing commits and `git diff <base>...<head>`. Run
   `git diff --check <base>...<head>` and the relevant tests. Capture the actual
   result from this revision using safe fixtures, or render the changed docs.
   Never publish personal paths, secrets, private projects or source media.
3. Give a **separate read-only agent** the issue, both IDs, checks and results,
   screenshot and any skipped work. Use this review request:

   > Verify the fetched base and HEAD yourself. Review the exact three-dot diff
   > and outgoing commits against the issue and rubrics above. Check correctness,
   > privacy, regressions and evidence. Report findings and risk. End with
   > `Approve <full base SHA> <full head SHA>` or `Block` with reasons. Block
   > failed checks, missing evidence or mismatched revisions. Do not edit or push.

4. Re-fetch the base and recheck both IDs before pushing. Stop on Block, a missing
   or stale verdict, failed checks or missing evidence. After any revision, rerun
   checks and independent review. Approval is not permission to push or merge.
   With push authorization, use only the reviewed commit and verify the remote
   tip afterward. Fill out the [PR template](.github/PULL_REQUEST_TEMPLATE.md).

For a single push with no existing hooks to override, paste the agent's literal
verdict line below. Set `EDITSUM_BASE` to the PR target branch. Do not generate
an approval from local Git values. The review is required even without the hook.

```sh
EDITSUM_BASE=main EDITSUM_REVIEW='<paste verdict line>' \
  git -c core.hooksPath=.githooks push -u origin HEAD
```
