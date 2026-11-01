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
