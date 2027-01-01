#!/usr/bin/env bash
# Hand the generated docs from docs-regen.yml's `render` job to its `publish` job.
#
# `render` runs the repo's dependencies and has no credentials. `publish` has
# the broker token and runs none of them. The artifact between them is
# UNTRUSTED: `accept` refuses it unless it holds exactly the files in DOCS.
#
#   docs-artifact.sh stage <dir>             copy the docs from the checkout to <dir>
#   docs-artifact.sh accept <zip> <checkout> check <zip>, then copy its docs over <checkout>
#
# Nothing in <checkout> is written until every check has passed.
set -euo pipefail

# Every file `bun run docs:render` writes (packages/prx/src/docs/verb.ts).
# A new target must be added here; until then `stage` fails and names it.
DOCS=(
  .claude/context/project.md
  .github/ISSUE_TEMPLATE/bug_report.yml
  .github/ISSUE_TEMPLATE/config.yml
  .github/ISSUE_TEMPLATE/feature_request.yml
  .github/PULL_REQUEST_TEMPLATE.md
  CODE_OF_CONDUCT.md
  CONTRIBUTING.md
  LICENSE
  README.md
  SECURITY.md
  docs/cli.md
  prx.jsonld
)

# %q keeps a hostile name from writing its own lines to the job log.
refuse() {
  printf '::error::docs-artifact: %s: %q\n' "$1" "$2" >&2
  exit 1
}

is_doc() {
  local doc
  for doc in "${DOCS[@]}"; do
    [ "${doc}" = "$1" ] && return 0
  done
  return 1
}

copy_docs() { # <from> <to>
  local doc
  for doc in "${DOCS[@]}"; do
    mkdir -p "$(dirname "$2/${doc}")"
    cat "$1/${doc}" > "$2/${doc}"
  done
}

require_docs() { # <dir>
  local doc
  for doc in "${DOCS[@]}"; do
    [ -f "$1/${doc}" ] && [ ! -L "$1/${doc}" ] || refuse "missing or not a regular file" "${doc}"
  done
}

stage() {
  local out="$1" entry
  while IFS= read -r -d '' entry; do
    is_doc "${entry:3}" || refuse "render changed a file that is not a generated doc" "${entry:3}"
  done < <(git status --porcelain=v1 -z --no-renames --untracked-files=all)
  require_docs .
  copy_docs . "${out}"
}

accept() {
  local zip="$1" checkout="$2" names name path
  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' EXIT

  # Names are checked before anything is unpacked. An exact match leaves no
  # room for `..`, an absolute path or a directory outside the list.
  names="$(zipinfo -1 "${zip}")"
  while IFS= read -r name; do
    is_doc "${name}" || refuse "path is not a generated doc" "${name}"
  done <<< "${names}"
  name="$(sort <<< "${names}" | uniq -d)"
  [ -z "${name}" ] || refuse "path appears twice" "${name}"

  unzip -q "${zip}" -d "${tmp}"

  # Checked again as unpacked: a name can be right and the entry still a symlink.
  while IFS= read -r -d '' path; do
    [ -f "${path}" ] && [ ! -L "${path}" ] || refuse "not a regular file" "${path#"${tmp}"/}"
    is_doc "${path#"${tmp}"/}" || refuse "path is not a generated doc" "${path#"${tmp}"/}"
  done < <(find "${tmp}" ! -type d -print0)
  require_docs "${tmp}"

  copy_docs "${tmp}" "${checkout}"
}

case "${1:-}" in
  stage) stage "${2:?usage: docs-artifact.sh stage <dir>}" ;;
  accept)
    accept "${2:?usage: docs-artifact.sh accept <zip> <checkout>}" \
      "${3:?usage: docs-artifact.sh accept <zip> <checkout>}"
    ;;
  *)
    echo "usage: docs-artifact.sh stage <dir> | accept <zip> <checkout>" >&2
    exit 2
    ;;
esac
