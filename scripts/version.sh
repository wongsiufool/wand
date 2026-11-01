# Shared by create_app_bundle.sh and create_dmg.sh (source it; not executable on its own).
# The repo-root VERSION file is the only place the version is defined (REL-02).

# Print the version from VERSION, or fail if it is missing or not MAJOR.MINOR.PATCH.
# Pre-release / build suffixes are rejected: CFBundleShortVersionString must be three integers.
wand_read_version() {
    local root="$1" version
    if [ ! -f "$root/VERSION" ]; then
        echo "✗ $root/VERSION not found" >&2
        return 1
    fi
    version="$(tr -d '[:space:]' < "$root/VERSION")"
    if [[ ! "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
        echo "✗ VERSION '$version' is not a valid MAJOR.MINOR.PATCH version" >&2
        return 1
    fi
    echo "$version"
}

# CFBundleVersion: commit count of HEAD, which only grows along the release branch.
wand_build_number() {
    git -C "$1" rev-list --count HEAD
}

# Full commit hash of HEAD, with a -dirty suffix when the working tree has changes.
wand_source_commit() {
    local root="$1" commit
    commit="$(git -C "$root" rev-parse HEAD)"
    if [ -n "$(git -C "$root" status --porcelain)" ]; then
        commit="$commit-dirty"
    fi
    echo "$commit"
}

# Fail if HEAD carries a version tag (v1.2.3 or 1.2.3) that disagrees with VERSION.
wand_check_tag() {
    local root="$1" version="$2" tag
    while IFS= read -r tag; do
        [[ "$tag" =~ ^v?[0-9]+(\.[0-9]+)*$ ]] || continue
        if [ "$tag" != "v$version" ] && [ "$tag" != "$version" ]; then
            echo "✗ HEAD is tagged '$tag' but VERSION is $version" >&2
            return 1
        fi
    done < <(git -C "$root" tag --points-at HEAD)
}

# Release gate (CX-16): the build number must never go backwards. CFBundleVersion is the commit
# count of HEAD, which a shallow clone, a shorter branch or a rebase can make smaller. Fails when
#   - the clone is shallow (the count would be meaningless), or
#   - an earlier release recorded in $dist (build-info with mode=release) or a version tag
#     (v1.2.3 / 1.2.3) has a higher build number, or the same one for a different commit.
# Rebuilding the same commit (same number, same commit) is fine. Ad-hoc builds are not checked.
wand_check_build_monotonic() {
    local root="$1" build="$2" dist="$3" head info tag tag_build tag_commit prev prev_commit
    if [ "$(git -C "$root" rev-parse --is-shallow-repository)" = "true" ]; then
        echo "✗ shallow clone: the build number (commit count) is not reliable; fetch the full history (git fetch --unshallow)" >&2
        return 1
    fi
    head="$(git -C "$root" rev-parse HEAD)"
    for info in "$dist"/*.build-info.txt; do
        [ -f "$info" ] || continue
        grep -qx 'mode=release' "$info" || continue
        prev="$(sed -n 's/^build_number=//p' "$info")"
        prev_commit="$(sed -n 's/^source_commit=//p' "$info")"
        [[ "$prev" =~ ^[0-9]+$ ]] || continue
        if [ "$build" -lt "$prev" ]; then
            echo "✗ build number $build is lower than the earlier release $(basename "$info") (build $prev)" >&2
            return 1
        fi
        if [ "$build" -eq "$prev" ] && [ "$prev_commit" != "$head" ]; then
            echo "✗ build number $build was already used by $(basename "$info") for commit $prev_commit" >&2
            return 1
        fi
    done
    while IFS= read -r tag; do
        [[ "$tag" =~ ^v?[0-9]+(\.[0-9]+)*$ ]] || continue
        tag_commit="$(git -C "$root" rev-list -n 1 "$tag")"
        tag_build="$(git -C "$root" rev-list --count "$tag")"
        if [ "$build" -lt "$tag_build" ]; then
            echo "✗ build number $build is lower than release tag $tag (build $tag_build)" >&2
            return 1
        fi
        if [ "$build" -eq "$tag_build" ] && [ "$tag_commit" != "$head" ]; then
            echo "✗ build number $build equals release tag $tag (build $tag_build) on another commit" >&2
            return 1
        fi
    done < <(git -C "$root" tag --list)
}
