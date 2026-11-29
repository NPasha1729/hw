#!/bin/bash
# Mac: double-click this file in Finder. Terminal opens and runs the kit from the stick.
cd "$(dirname "$0")" || exit 1
exec /bin/bash ./go.sh "$@"
