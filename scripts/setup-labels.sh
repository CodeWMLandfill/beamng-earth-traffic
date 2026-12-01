#!/usr/bin/env bash
# Creates or updates the labels listed in .github/labels.yml.
# Usage: scripts/setup-labels.sh [owner/repo]   (needs the gh CLI, logged in)
set -euo pipefail
REPO="${1:-DeRamp/beamng-earth-traffic}"
label() {
  gh label create "$1" --repo "$REPO" --color "$2" --description "$3" --force
}
label bug                    d73a4a "Something is broken"
label suggestion             a2eeef "Idea or feature request; waits for the maintainer's approval"
label from-agent             5319e7 "Filed by an AI agent through the API or MCP"
label from-player            0e8a16 "Filed by a player (in-game button or web form)"
label needs-triage           fbca04 "New; the scheduled fixer will look at it"
label claude-fixing          1d76db "The scheduled fixer is working on a PR for this"
label fixed-awaiting-release c2e0c6 "Fix merged to main; ships in the next release"
