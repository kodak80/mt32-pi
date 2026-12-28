#!/usr/bin/env bash
#
# Checks a bundled library's own repository for a new stable release. If there
# is one, commits the update to a new branch, starts a test build of it, and
# opens a pull request.
#
# Usage: update_dependency.sh <submodule path> <regex matching stable release tags>

set -euo pipefail

path="$1"
tag_regex="$2"
name=$(basename "$path")
url=$(git config --file .gitmodules "submodule.$path.url")
web_url="${url%.git}"
current_commit=$(git rev-parse "HEAD:$path")

# Annotated tags are listed twice; the second entry (ending in ^{}) has the commit that the tag points to
declare -A commits
while read -r commit ref; do
	tag="${ref#refs/tags/}"
	tag="${tag%^\{\}}"
	if [[ "$tag" =~ $tag_regex ]]; then
		commits["$tag"]="$commit"
	fi
done < <(git ls-remote --tags "$url")

if [ "${#commits[@]}" -eq 0 ]; then
	echo "::error::No release tags matching '$tag_regex' were found in $url"
	exit 1
fi

current_tag=""
for tag in "${!commits[@]}"; do
	if [ "${commits[$tag]}" = "$current_commit" ]; then
		current_tag="$tag"
	fi
done

latest_tag=$(printf '%s\n' "${!commits[@]}" | sort -V | tail -n 1)

if [ "$latest_tag" = "$current_tag" ]; then
	echo "$name is up to date ($current_tag)"
	exit 0
fi

current_name="${current_tag:-${current_commit:0:7}}"
branch="update/$name-$latest_tag"

if [ -n "$(git ls-remote --heads origin "refs/heads/$branch")" ]; then
	echo "$name $latest_tag is available, and branch $branch already exists for it"
	exit 0
fi

echo "Updating $name from $current_name to $latest_tag"
git checkout -q -b "$branch"
git update-index --cacheinfo "160000,${commits[$latest_tag]},$path"
git commit -q -m "Update $name to $latest_tag"
git push -q origin "$branch"

# Pushes made by a workflow don't start other workflows, so start the test build explicitly
gh workflow run ci.yml --ref "$branch"

body="Updates [$name]($web_url) from \`$current_name\` to \`$latest_tag\`.

- [Changes in this update]($web_url/compare/${current_tag:-$current_commit}...$latest_tag)
- [Test build]($GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/workflows/ci.yml?query=branch%3A$branch)

A passing build only shows that it compiles. Try the \`sdcard\` package from the test build on a real Raspberry Pi before merging. If the build fails, mt32-pi or its patch for $name probably needs changing to suit the new version."

if ! gh pr create --base "$GITHUB_REF_NAME" --head "$branch" --title "Update $name to $latest_tag" --body "$body"; then
	echo "::warning::$name $latest_tag is ready on branch $branch, but the pull request couldn't be opened. Turn on 'Allow GitHub Actions to create and approve pull requests' in Settings > Actions > General."
fi
