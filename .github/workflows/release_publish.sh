#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

# publishes the draft of a tag, and that cannot be taken back: release_publish.sh v0.2.0
# stops when the run failed, a file is missing, or the tag no longer names the commit of the archive
set -o errexit -o nounset -o pipefail

TAG=${1:?usage: release_publish.sh v0.2.0}
REPO=${2:-miinso/rules_fortran}
ARCHIVE="rules_fortran-${TAG}.tar.gz"

stop() {
  echo "not published: $*" >&2
  exit 1
}

# asks first: a draft and its tag can still change while somebody reads the prompt
read -r -p "publish $TAG of $REPO for good, if each check passes? type the tag: " answer
[ "$answer" = "$TAG" ] || stop "you typed '$answer'"

locked=$(gh api "repos/$REPO/immutable-releases" --jq .enabled)
[ "$locked" = true ] || stop "immutable releases are off in $REPO"

draft=$(gh release view "$TAG" -R "$REPO" --json isDraft --jq .isDraft)
[ "$draft" = true ] || stop "$TAG is no draft"

for file in "$ARCHIVE" "$ARCHIVE.intoto.jsonl"; do
  state=$(gh release view "$TAG" -R "$REPO" --json assets --jq ".assets[] | select(.name == \"$file\") | .state")
  [ "$state" = uploaded ] || stop "the draft has no $file"
done

commit=$(gh api "repos/$REPO/commits/refs%2Ftags%2F$TAG" --jq .sha)
run=$(gh run list -R "$REPO" --workflow release.yaml --branch "$TAG" --commit "$commit" --limit 1 --json conclusion --jq '.[].conclusion')
[ "$run" = success ] || stop "the last run of $TAG at $commit ended with '${run:-no run}'"

dir=$(mktemp -d)
trap 'rm -r "$dir"' EXIT
gh release download "$TAG" -R "$REPO" --pattern "$ARCHIVE" --dir "$dir"
# no pipe: git reads the first block only, and gzip would fail
gzip -dc "$dir/$ARCHIVE" > "$dir/tar"
packed=$(git get-tar-commit-id < "$dir/tar") || stop "the archive names no commit"
[ "$packed" = "$commit" ] || stop "the archive comes from $packed, and the tag names $commit"

integrity="sha256-$(openssl dgst -sha256 -binary "$dir/$ARCHIVE" | openssl base64 -A)"
gh release view "$TAG" -R "$REPO" --json body --jq .body | grep -qF "$integrity" || stop "the notes do not name $integrity"
gh attestation verify "$dir/$ARCHIVE" -R "$REPO" --source-digest "$commit" --signer-repo bazel-contrib/.github > /dev/null || stop "the attestation names another commit"

echo "$TAG: commit $commit, $integrity"
gh release edit "$TAG" -R "$REPO" --tag "$TAG" --verify-tag --draft=false
# github attests a release some seconds after it is public
for _ in {1..12}; do
  sleep 5
  if gh release verify "$TAG" -R "$REPO"; then exit; fi
done
echo "published, but gh release verify still fails for $TAG" >&2
exit 1
