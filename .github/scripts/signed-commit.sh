#!/usr/bin/env bash
# Create a SIGNED commit on a branch, via the GitHub GraphQL API.
#
# WHY THIS EXISTS
# `git commit` + `git push` produces an UNSIGNED commit no matter which token
# pushes it — App token, GITHUB_TOKEN, PAT, all the same. The org's
# `default-branch-protection` ruleset requires signed commits, so every
# release PR opened by version.yml and release-binary.yml was BLOCKED and had
# to be merged with `gh pr merge --admin`. Two overrides per release, and an
# override that becomes routine stops being a control.
#
# Commits created through `createCommitOnBranch` are signed by GitHub itself,
# so the rule is satisfied rather than bypassed. No signing key, no PEM in the
# repo — which is the same posture the broker mint already takes for tokens.
#
# USAGE
#   .github/scripts/signed-commit.sh <branch> <message>
#
# Commits every change in the working tree (adds, edits, deletes, untracked —
# .gitignore honoured), exactly like `git add -A && git commit`. Exits 0
# without committing when the tree is clean, so callers can invoke it
# unconditionally.
#
# Requires: GH_TOKEN with contents:write, GITHUB_REPOSITORY, jq, gh.
# The branch is force-pointed at the current HEAD first, so this replaces
# `git checkout -B <branch>` + `git push -f` as well as the commit.
set -euo pipefail

branch="${1:?usage: signed-commit.sh <branch> <message>}"
message="${2:?usage: signed-commit.sh <branch> <message>}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"

base_sha="$(git rev-parse HEAD)"

# Stage everything so a single diff enumerates adds, edits and deletes.
git add -A
if git diff --cached --quiet; then
  echo "signed-commit: working tree clean, nothing to commit"
  exit 0
fi

# createCommitOnBranch needs the branch to exist and its head to equal
# expectedHeadOid. Point it at our base commit — creating it if this is the
# first release on that name, force-updating if a previous run left it behind.
if gh api "repos/${repo}/git/ref/heads/${branch}" >/dev/null 2>&1; then
  gh api -X PATCH "repos/${repo}/git/refs/heads/${branch}" \
    -F sha="${base_sha}" -F force=true >/dev/null
else
  gh api -X POST "repos/${repo}/git/refs" \
    -f ref="refs/heads/${branch}" -f sha="${base_sha}" >/dev/null
fi

# Build fileChanges. Contents must be base64; `tr -d` because base64 wraps.
#
# File bytes never travel through argv. Passing a file's base64 (or the JSON
# that holds it) as a jq argument dies with "Argument list too long" (exit 126)
# once one file is large: a single argument is capped at 128 KiB on Linux.
# That is how version.yml failed on every push to main. Everything goes
# through files under $tmp, read with --rawfile / --slurpfile.
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
echo '[]' > "${tmp}/additions.json"
echo '[]' > "${tmp}/deletions.json"
while IFS= read -r -d '' path; do
  base64 < "${path}" | tr -d '\n' > "${tmp}/contents.b64"
  jq -c --arg p "${path}" --rawfile c "${tmp}/contents.b64" \
    '. + [{path: $p, contents: $c}]' "${tmp}/additions.json" > "${tmp}/next.json"
  mv "${tmp}/next.json" "${tmp}/additions.json"
done < <(git diff --cached --name-only -z --diff-filter=ACMR)

while IFS= read -r -d '' path; do
  jq -c --arg p "${path}" '. + [{path: $p}]' "${tmp}/deletions.json" > "${tmp}/next.json"
  mv "${tmp}/next.json" "${tmp}/deletions.json"
done < <(git diff --cached --name-only -z --diff-filter=D)

jq -nc \
  --arg repo "${repo}" \
  --arg branch "${branch}" \
  --arg headline "${message}" \
  --arg oid "${base_sha}" \
  --slurpfile additions "${tmp}/additions.json" \
  --slurpfile deletions "${tmp}/deletions.json" \
  '{input: {
      branch: {repositoryNameWithOwner: $repo, branchName: $branch},
      message: {headline: $headline},
      expectedHeadOid: $oid,
      fileChanges: {additions: $additions[0], deletions: $deletions[0]}
    }}' > "${tmp}/variables.json"

read -r -d '' query <<'GRAPHQL' || true
mutation ($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) {
    commit { oid }
  }
}
GRAPHQL

oid="$(jq -nc --arg q "${query}" --slurpfile v "${tmp}/variables.json" '{query: $q, variables: $v[0]}' \
  | gh api graphql --input - --jq '.data.createCommitOnBranch.commit.oid')"

[ -n "${oid}" ] || { echo "::error::createCommitOnBranch returned no commit oid"; exit 1; }

# Assert the thing this script exists to guarantee. If GitHub ever stops
# signing API-created commits, fail here — loudly, at the point of cause —
# rather than letting a release PR get quietly blocked again downstream.
verified="$(gh api "repos/${repo}/commits/${oid}" --jq '.commit.verification.verified')"
if [ "${verified}" != "true" ]; then
  reason="$(gh api "repos/${repo}/commits/${oid}" --jq '.commit.verification.reason')"
  echo "::error::commit ${oid} is NOT signed (reason: ${reason}) — the ruleset will block this PR"
  exit 1
fi

echo "signed-commit: created ${oid} on ${branch} (verified)"

# Leave the local checkout consistent with what we just pushed, so any later
# step in the same job sees a clean tree rather than the staged changes.
git reset --hard "${base_sha}" >/dev/null
