#!/usr/bin/env bash
# Exercise the release workflow against a disposable local remote.
set -euo pipefail
resolver="$(cd "$(dirname "$0")/../.." && pwd)/tools/release_metadata.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" GIT_CONFIG_NOSYSTEM=1
git init -q -b candidate "$tmp/origin"
cd "$tmp/origin"
git config user.name "Release test"
git config user.email "release@example.invalid"
mkdir tools
touch tools/distribution.py ADDITIONAL_TERMS.md
echo 1.2.3 > VERSION
git add .
git commit -qm "Release"
released=$(git rev-parse HEAD)
git tag v1.2.3-retry
cp "$resolver" tools/release_metadata.sh
git add tools/release_metadata.sh
git commit -qm "Candidate with unchanged VERSION"
candidate=$(git rev-parse HEAD)
git tag v1.2.3-rc
git clone -q --depth=1 --no-tags "file://$tmp/origin" "$tmp/build"
cd "$tmp/build"

export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_SHA="$candidate"
export GITHUB_REF=refs/heads/candidate GITHUB_REF_NAME=candidate
export GITHUB_OUTPUT="$tmp/metadata"
resolve() {
    git checkout -q --detach "$candidate"
    : > "$GITHUB_OUTPUT"
    VERIFY_ONLY="$1" INPUT_TAG="$2" bash tools/release_metadata.sh
}
check_revision() {
    test "$(git rev-parse HEAD)" = "$1"
    diff -u - "$GITHUB_OUTPUT" <<EOF
commit=$1
create_tag=$2
version=1.2.3
tag=$3
EOF
}

# Only a publication can request a new tag.
resolve false ""
check_revision "$candidate" true v1.2.3
resolve true ""
check_revision "$candidate" false v1.2.3

# A release with this VERSION already exists. Rehearse the selected revision.
git -C "$tmp/origin" tag -a v1.2.3 -m "Release" "$released"
resolve true ""
check_revision "$candidate" false v1.2.3
if GITHUB_SHA="$released" resolve true "" 2>"$tmp/error"; then
    echo "Accepted a checkout that differs from the dispatch SHA" >&2
    exit 1
fi
grep -Fq "Expected dispatch commit $released, checked out $candidate" "$tmp/error"
test ! -s "$GITHUB_OUTPUT"

# A publish retry or explicit tag rebuild still uses the tagged commit.
resolve false ""
check_revision "$released" false v1.2.3
resolve true v1.2.3-retry
check_revision "$released" false v1.2.3-retry
resolve false v1.2.3-retry
check_revision "$released" false v1.2.3-retry
if resolve false v1.2.3-missing 2>"$tmp/error"; then
    echo "Accepted a missing explicit tag" >&2
    exit 1
fi
test ! -s "$GITHUB_OUTPUT"

# A tag push builds its event checkout, even with a different VERSION label.
GITHUB_EVENT_NAME=push GITHUB_REF=refs/tags/v1.2.3-rc GITHUB_REF_NAME=v1.2.3-rc resolve "" ""
check_revision "$candidate" false v1.2.3-rc
