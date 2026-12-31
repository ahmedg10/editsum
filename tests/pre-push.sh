#!/bin/sh
set -eu

hooks=$(git rev-parse --show-toplevel)/.githooks
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git init -q --bare "$tmp/remote"
git init -q -b main "$tmp/work"
cd "$tmp/work"
git config user.name 'Hook test'
git config user.email 'hook@example.invalid'
git remote add origin ../remote
git commit -qm base --allow-empty
git push -q origin main
git switch -qc topic
git commit -qm change --allow-empty
git config core.hooksPath "$hooks"

expect_block() {
    if git push -q origin "$@" 2>"$tmp/errors"; then
        echo "Unexpectedly pushed $*" >&2
        exit 1
    fi
    grep -q '^editsum:' "$tmp/errors" || { cat "$tmp/errors" >&2; exit 1; }
}

base=$(git rev-parse main)
head=$(git rev-parse HEAD)
export EDITSUM_BASE=main
unset EDITSUM_REVIEW
expect_block HEAD
export EDITSUM_REVIEW="Block $base $head"
expect_block HEAD
export EDITSUM_REVIEW="Approve $head $head"
expect_block HEAD
export EDITSUM_REVIEW="Approve $base $head"
expect_block main:refs/heads/topic
expect_block HEAD HEAD:refs/heads/other
touch unreviewed
expect_block HEAD
rm unreviewed
git push -q origin HEAD
test "$(git rev-parse origin/topic)" = "$head"
git commit -qm revised --allow-empty
expect_block HEAD
