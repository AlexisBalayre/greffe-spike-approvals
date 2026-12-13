#!/bin/bash
# Sign an approval of the reviewed head of a PR and record it on the audit branch, in a clone of the
# repository: bash approve.sh <pr> <reviewed-head-sha>
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: bash approve.sh <pr> <reviewed-head-sha>" >&2; exit 2; }
pr=$1 reviewed=$2
key=${GREFFE_KEY:-$HOME/.ssh/greffe-spike/id_ecdsa_sk_rk_greffe-spike}
export SSH_SK_PROVIDER=/usr/lib/ssh-keychain.dylib

# The check compares the name GitHub gives, which a clone URL can spell differently.
url=$(git remote get-url origin)
repo=${GREFFE_REPO:-$(gh repo view "$url" --json nameWithOwner -q .nameWithOwner)}

git fetch --quiet origin main greffe-audit "refs/pull/$pr/head"
head=$(git ls-remote origin "refs/pull/$pr/head" | cut -f1)
[ -n "$head" ] || { echo "no PR #$pr on origin" >&2; exit 1; }
[ "$head" = "$reviewed" ] || { echo "PR #$pr is at $head, not the reviewed $reviewed" >&2; exit 1; }
git fetch --quiet origin "$head"

id=$(od -An -v -N16 -tx1 /dev/urandom | tr -d ' \n')
work=$(mktemp -d "${TMPDIR:-/tmp}/greffe.XXXXXX")
trap 'rm -rf "$work"' EXIT
printf 'greffe-approval v1\nrepo: %s\npr: %s\naction: merge\nhead: %s\nid: %s\n' \
  "$repo" "$pr" "$head" "$id" >"$work/$id.payload"

# The Touch ID prompt does not show what is signed, so show it here first.
git --no-pager log --oneline "origin/main..$head"
git --no-pager diff --stat "origin/main...$head"
echo
cat "$work/$id.payload"
read -r -p "Sign this? [y/N] " answer
[ "$answer" = y ] || { echo "nothing signed" >&2; exit 1; }
ssh-keygen -q -Y sign -f "$key" -n greffe-approval "$work/$id.payload"

export GIT_INDEX_FILE="$work/index"
export GIT_AUTHOR_NAME=greffe-spike GIT_AUTHOR_EMAIL=spike@greffe.invalid
export GIT_COMMITTER_NAME=greffe-spike GIT_COMMITTER_EMAIL=spike@greffe.invalid
git read-tree origin/greffe-audit
for suffix in payload payload.sig; do
  blob=$(git hash-object -w "$work/$id.$suffix")
  git update-index --add --cacheinfo "100644,$blob,records/$id.${suffix#payload.}"
done
commit=$(git commit-tree "$(git write-tree)" -p origin/greffe-audit -m "approve PR #$pr at $head")
git push origin "$commit:refs/heads/greffe-audit"
