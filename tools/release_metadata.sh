#!/usr/bin/env bash
# Resolve the source for every build and the corresponding source archive.
set -euo pipefail

version=$(tr -d '[:space:]' < VERSION)
commit=$(git rev-parse HEAD)
create_tag=false
if [[ "$GITHUB_EVENT_NAME" == workflow_dispatch && -n "$INPUT_TAG" ]]; then
    tag="$INPUT_TAG"
elif [[ "$GITHUB_REF" == refs/tags/* ]]; then
    tag="$GITHUB_REF_NAME"
else
    tag="v$version"
fi

if [[ "$GITHUB_EVENT_NAME" == workflow_dispatch ]]; then
    git check-ref-format "refs/tags/$tag"
    if [[ "$VERIFY_ONLY" == true && -z "$INPUT_TAG" ]]; then
        # The selected branch may still carry the previous release's VERSION.
        if [[ "$commit" != "$GITHUB_SHA" ]]; then
            echo "Expected dispatch commit $GITHUB_SHA, checked out $commit" >&2
            exit 1
        fi
    else
        # A publish retry can start from a newer workflow on main.
        existing=$(git ls-remote --refs origin "refs/tags/$tag")
        if [[ -n "$INPUT_TAG" || -n "$existing" ]]; then
            git fetch --depth=1 --no-tags origin "refs/tags/$tag"
            git checkout --detach FETCH_HEAD
            version=$(tr -d '[:space:]' < VERSION)
            commit=$(git rev-parse HEAD)
        else
            create_tag=true
        fi
    fi
fi

if [[ ! -f tools/distribution.py || ! -f ADDITIONAL_TERMS.md ]]; then
    echo "This revision predates the license change. Leave its release intact." >&2
    exit 1
fi
{
    echo "commit=$commit"
    echo "create_tag=$create_tag"
    echo "version=$version"
    echo "tag=$tag"
} >> "$GITHUB_OUTPUT"
echo "Building Luma $version from commit $commit"
