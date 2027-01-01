#!/usr/bin/env bash
# Tests for docs-artifact.sh: the publish job must refuse anything that is not
# exactly the generated docs. No token, no network. Run by ci.yml.
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/docs-artifact.sh"
repo="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
failed=0

pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failed=1; }

# A scratch repository holding this repo's real generated docs, so the list in
# docs-artifact.sh is tested against files that exist.
src="${work}/src"
mkdir -p "${src}"
git -C "${repo}" archive HEAD -- .claude/context .github README.md LICENSE \
  CODE_OF_CONDUCT.md CONTRIBUTING.md SECURITY.md prx.jsonld docs/cli.md | tar -x -C "${src}"
git -C "${src}" init -q
git -C "${src}" add -A
git -C "${src}" -c user.name=test -c user.email=test@example.invalid \
  -c commit.gpgsign=false commit -qm base

# --- stage -------------------------------------------------------------------
echo "regenerated" >> "${src}/docs/cli.md"
(cd "${src}" && "${script}" stage "${work}/good")
(cd "${work}/good" && zip -qrD "${work}/good.zip" .)
pass "stage: accepts a changed doc"

stage_refuses() { # <label> <file to change>
  mkdir -p "$(dirname "${src}/$2")"
  echo "x" >> "${src}/$2"
  if out="$(cd "${src}" && "${script}" stage "${work}/never" 2>&1)"; then
    fail "stage: refuses $1"
  elif [[ "${out}" == *"$2"* ]] && [ ! -e "${work}/never" ]; then
    pass "stage: refuses $1"
  else
    fail "stage: refuses $1 (wrong reason: ${out})"
  fi
  git -C "${src}" checkout -q -- .github
  git -C "${src}" clean -qfd
}
stage_refuses "a changed workflow" .github/workflows/ci.yml
stage_refuses "a new file" packages/evil.ts

# --- accept ------------------------------------------------------------------
fresh() {
  rm -rf "${work}/dest"
  mkdir "${work}/dest"
  echo "untouched" > "${work}/dest/README.md"
}

fresh
"${script}" accept "${work}/good.zip" "${work}/dest"
if diff -r "${work}/good" "${work}/dest"; then
  pass "accept: copies exactly the staged docs"
else
  fail "accept: copies exactly the staged docs"
fi

accept_refuses() { # <label> <zip> <reason> <path>
  fresh
  if out="$("${script}" accept "$2" "${work}/dest" 2>&1)"; then
    fail "accept: refuses $1"
  elif [[ "${out}" != *"$3: $4"* ]]; then
    fail "accept: refuses $1 (wrong reason: ${out})"
  elif [ "$(find "${work}/dest" ! -type d)" != "${work}/dest/README.md" ] ||
    [ "$(cat "${work}/dest/README.md")" != "untouched" ]; then
    fail "accept: refuses $1 (but wrote to the checkout)"
  else
    pass "accept: refuses $1"
  fi
}

add() { # <zip name> <path as stored>: good.zip plus one more entry
  cp "${work}/good.zip" "${work}/$1"
  mkdir -p "${work}/extra/in/$(dirname "$2")"
  echo "evil" > "${work}/extra/in/$2"
  (cd "${work}/extra/in" && zip -q "${work}/$1" "$2")
}
not_doc="path is not a generated doc"

add workflow.zip .github/workflows/evil.yml
accept_refuses "a workflow file" "${work}/workflow.zip" "${not_doc}" .github/workflows/evil.yml

add other-doc.zip docs/evil.md
accept_refuses "a file in docs/ that is not generated" "${work}/other-doc.zip" "${not_doc}" docs/evil.md

add dotdot.zip ../evil.md
accept_refuses "a path with .." "${work}/dotdot.zip" "${not_doc}" ../evil.md

add dotdot-doc.zip docs/../README.md
accept_refuses "a .. path that ends at a real doc" "${work}/dotdot-doc.zip" "${not_doc}" docs/../README.md

# A symlink under an allowed name: only the unpacked check can see it.
cp -R "${work}/good" "${work}/linked"
rm "${work}/linked/README.md"
ln -s /etc/passwd "${work}/linked/README.md"
(cd "${work}/linked" && zip -qryD "${work}/symlink.zip" .)
accept_refuses "a symlink under a doc's name" "${work}/symlink.zip" "not a regular file" README.md

# A symlinked directory.
cp "${work}/good.zip" "${work}/symlink-dir.zip"
ln -s /tmp "${work}/extra/in/evil-dir"
(cd "${work}/extra/in" && zip -qy "${work}/symlink-dir.zip" evil-dir)
accept_refuses "a symlinked directory" "${work}/symlink-dir.zip" "${not_doc}" evil-dir

cp "${work}/good.zip" "${work}/missing.zip"
zip -qd "${work}/missing.zip" docs/cli.md
accept_refuses "an artifact with a doc missing" "${work}/missing.zip" "missing or not a regular file" docs/cli.md

exit "${failed}"
