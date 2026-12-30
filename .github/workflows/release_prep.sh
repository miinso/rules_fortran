#!/usr/bin/env bash
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0

# makes the archive of a release and prints the start of its notes. the release
# workflow runs it, and puts github's list of changes below
set -o errexit -o nounset -o pipefail

TAG=${1:-${GITHUB_REF_NAME}}
VERSION="${TAG#v}"
PREFIX="rules_fortran-${VERSION}"
ARCHIVE="rules_fortran-${TAG}.tar.gz"

# the archive carries this version for good, and a registry compares it
if ! grep -q "^    version = \"${VERSION}\",\$" MODULE.bazel; then
  echo "MODULE.bazel does not have version = \"${VERSION}\"" >&2
  exit 1
fi

# the attestation names the commit of the push. a tag that moved since then, or a
# branch with the name of the tag, gives another tree
if [ -n "${GITHUB_SHA:-}" ]; then
  for ref in HEAD "refs/tags/${TAG}^{commit}"; do
    if [ "$(git rev-parse "$ref")" != "$GITHUB_SHA" ]; then
      echo "$ref is not the pushed commit $GITHUB_SHA" >&2
      exit 1
    fi
  done
fi

git archive --format=tar --prefix="${PREFIX}/" "refs/tags/${TAG}" | gzip > "${ARCHIVE}"
INTEGRITY="sha256-$(openssl dgst -sha256 -binary "${ARCHIVE}" | openssl base64 -A)"

cat << EOF
## Setup

Needs Bazel 8, 9 or 10. The Bazel Central Registry does not have the module yet, so add both to your \`MODULE.bazel\`:

\`\`\`starlark
bazel_dep(name = "rules_fortran", version = "${VERSION}")
archive_override(
    module_name = "rules_fortran",
    integrity = "${INTEGRITY}",
    strip_prefix = "${PREFIX}",
    urls = ["https://github.com/miinso/rules_fortran/releases/download/${TAG}/${ARCHIVE}"],
)
\`\`\`
EOF
