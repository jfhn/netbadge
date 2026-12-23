#!/usr/bin/bash
set -euo pipefail

# Optional helper: installs a narrowly scoped Polkit rule so the current local user can
# start and stop the EasyTier systemd unit from Netbadge without a password prompt.
# Scoped strictly to: active local user + org.freedesktop.systemd1.manage-units + one unit + start/stop.

if [[ $EUID == 0 ]]; then
    printf '%s\n' 'Run this script as your regular user; it will invoke sudo when writing the rule.' >&2
    exit 1
fi

target_user=${1:-$USER}
target_unit=${2:-easytier.service}

if [[ ! $target_user =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    printf '%s\n' "Invalid username: $target_user" >&2
    exit 1
fi
if [[ ! $target_unit =~ ^[A-Za-z0-9@._-]+\.service$ ]]; then
    printf '%s\n' "Invalid systemd service unit name: $target_unit" >&2
    exit 1
fi

rule_path=/etc/polkit-1/rules.d/50-netbadge-easytier.rules

printf 'Installing Polkit rule at %s for user "%s" and unit "%s" (start/stop only)...\n' \
    "$rule_path" "$target_user" "$target_unit"

sudo tee "$rule_path" >/dev/null <<EOF
// Allow $target_user (active local session) to start/stop $target_unit from Netbadge.
polkit.addRule(function(action, subject) {
    if (
        action.id === "org.freedesktop.systemd1.manage-units" &&
        action.lookup("unit") === "$target_unit" &&
        (action.lookup("verb") === "start" || action.lookup("verb") === "stop") &&
        subject.user === "$target_user" &&
        subject.local &&
        subject.active
    ) {
        return polkit.Result.YES;
    }
});
EOF

sudo chmod 0644 "$rule_path"
printf '%s\n' 'Done. EasyTier toggling in Netbadge now works without a password prompt.'
