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

git archive --format=tar --prefix="${PREFIX}/" "${TAG}" | gzip > "${ARCHIVE}"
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
