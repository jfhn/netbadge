#!/usr/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
plugin=$(pwd -P)/netbadge
plugins=${NOCTALIA_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/noctalia}/plugins
link=$plugins/netbadge
if [[ -e $link || -L $link ]] && [[ $(readlink -f -- "$link") != "$plugin" ]]; then
    printf '%s\n' "Another plugin already exists at $link." >&2
    exit 1
fi
mkdir -p -- "$plugins"
ln -sfn -- "$plugin" "$link"
printf '%s\n' 'Restart Noctalia, enable Netbadge in Settings > Plugins.'
