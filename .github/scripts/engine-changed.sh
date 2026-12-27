#!/bin/sh
# Prints engine=false if the pull request checked out here changes only the app and documentation,
# and engine=true otherwise. HEAD must be the merge that GitHub makes for a pull request.
# Usage: engine-changed.sh event-name
set -eu
if [ "$1" = pull_request ]; then
    changed=$(git diff --name-only HEAD^1 HEAD)
    if [ -n "$changed" ] && ! printf '%s\n' "$changed" | grep -qvE '^(App|docs)/|\.md$'; then
        echo engine=false
        exit
    fi
fi
echo engine=true
