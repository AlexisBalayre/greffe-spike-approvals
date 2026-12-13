#!/bin/bash
# Is this exact head approved? bash verify.sh <owner/repo> <pr> <head-sha> <trusted-ref> <audit-ref>
# The signers file is read from <trusted-ref>, never from the PR.
set -euo pipefail

[ $# -eq 5 ] || { echo "usage: bash verify.sh <owner/repo> <pr> <head-sha> <trusted-ref> <audit-ref>" >&2; exit 2; }
repo=$1 pr=$2 head=$3 trusted=$4 audit=$5

refuse() { echo "refused: $*" >&2; exit 1; }

[ "$(git rev-parse --is-shallow-repository)" = false ] || refuse "shallow clone: the audit history is incomplete"

# A ruleset stops a rewrite, not a normal commit that deletes a record: read the whole history.
changes=$(git -c log.showRoot=true log -m --no-renames --name-status --format= "$audit")
altered=$(grep -v -e '^A' -e '^$' <<<"$changes" || true)
[ -z "$altered" ] || refuse "a record was changed or removed:
$altered"

work=$(mktemp -d "${TMPDIR:-/tmp}/greffe.XXXXXX")
trap 'rm -rf "$work"' EXIT
git cat-file blob "$trusted:.greffe/allowed_signers" >"$work/signers"

# Prints the flags byte of a security-key signature, and nothing for any other kind. Walks the
# length-prefixed fields rather than counting from the end, where bytes could be appended.
sk_flags() {
  local hex pos=20 field
  hex=$(grep -v '^-----' "$1" | base64 -d | od -An -v -tx1 | tr -d ' \n')
  skip() { pos=$((pos + 8 + 2 * 16#${hex:pos:8})); }
  for field in publickey namespace reserved hashalg; do skip; done
  pos=$((pos + 8))
  [ "${hex:pos+8:6}" = 736b2d ] || return 0 # "sk-"
  skip
  skip
  echo "${hex:pos:2}"
}

records=$(git ls-tree --name-only "$audit" records/)
while read -r path; do
  [[ $path == *.payload ]] || continue
  id=$(basename "$path" .payload)
  printf 'greffe-approval v1\nrepo: %s\npr: %s\naction: merge\nhead: %s\nid: %s\n' \
    "$repo" "$pr" "$head" "$id" >"$work/expected"
  git cat-file blob "$audit:$path" | cmp -s - "$work/expected" || continue
  git cat-file blob "$audit:records/$id.sig" >"$work/sig" 2>/dev/null || continue
  ssh-keygen -Y verify -f "$work/signers" -I approver -n greffe-approval -s "$work/sig" \
    <"$work/expected" >/dev/null 2>&1 || continue
  # ssh-keygen accepts a security-key signature without user presence (0x01). Requiring the bit
  # is no proof of a touch for a Secure Enclave key: Apple's provider copies it from the caller.
  # There the touch rests on how the listed key was enrolled, which no clone can check.
  flags=$(sk_flags "$work/sig")
  if [ -z "$flags" ] || [ $((16#$flags & 1)) -ne 1 ]; then
    echo "record $id: signature flags '${flags:-none}' lack user presence" >&2
    continue
  fi
  echo "approved: record $id, PR #$pr at $head"
  exit 0
done <<<"$records"
refuse "no valid approval of PR #$pr at $head"
