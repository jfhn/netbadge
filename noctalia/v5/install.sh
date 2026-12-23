#!/usr/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

if [[ $EUID == 0 ]]; then
    printf '%s\n' 'Run install.sh as your user.' >&2
    exit 1
fi

project=$(pwd -P)
if [[ $project == *[[:space:]]* ]]; then
    printf '%s\n' "Noctalia cannot register a plugin path that contains spaces: $project." >&2
    exit 1
fi

noctalia plugins lint netbadge

noctalia msg plugins source remove netbadge >/dev/null 2>&1 || true
noctalia msg plugins source add netbadge path "$project"
noctalia msg plugins enable jfhn/netbadge

printf '%s\n' 'Netbadge installed and enabled for Noctalia v5.'
printf '%s\n' 'Add the "Netbadge" widget to your bar in Settings > Bar, and configure providers in Settings > Plugins.'
printf '%s\n' 'Optional: run noctalia/v5/setup-easytier-polkit.sh to allow toggling easytier.service without a password prompt.'
