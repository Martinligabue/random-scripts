#!/usr/bin/env bash
set -euo pipefail

# Migrate all system Flatpak apps to user installs, preserving overrides.
# Usage: ./migrate-flatpaks.sh [--dry-run]

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

log()  { echo "[INFO]  $*"; }
warn() { echo "[WARN]  $*" >&2; }
die()  { echo "[ERROR] $*" >&2; exit 1; }

# Require flatpak
command -v flatpak &>/dev/null || die "flatpak is not installed."

# Collect apps first (avoid subshell variable-loss from pipe)
mapfile -t app_lines < <(flatpak list --system --app --columns=application,origin)

[[ ${#app_lines[@]} -eq 0 ]] && { log "No system Flatpak apps found. Nothing to do."; exit 0; }

for line in "${app_lines[@]}"; do
    app_id=$(cut -f1 <<< "$line")
    origin=$(cut -f2  <<< "$line")
    [[ -z "$app_id" ]] && continue

    log "Processing: $app_id (origin: $origin)"

    # 1. Capture overrides BEFORE doing anything destructive
    overrides=$(flatpak override --system --show "$app_id" 2>/dev/null || true)

    # 2. Install to user FIRST — only uninstall if this succeeds
    if flatpak info --user "$app_id" &>/dev/null; then
        log "  Already installed at user level, skipping install."
    else
        if $DRY_RUN; then
            log "  [dry-run] Would install $app_id from $origin (user)"
        else
            if ! flatpak install --user --noninteractive "$origin" "$app_id"; then
                warn "  Install failed for $app_id — skipping uninstall to avoid data loss."
                continue
            fi
        fi
    fi

    # 3. Only now remove the system copy
    if $DRY_RUN; then
        log "  [dry-run] Would uninstall $app_id (system)"
    else
        if ! sudo flatpak uninstall --system --noninteractive "$app_id"; then
            warn "  System uninstall failed for $app_id — leaving user install in place."
            continue
        fi
    fi

    # 4. Re-apply overrides safely — parse and replay key=value pairs
    if [[ -n "$overrides" ]]; then
        log "  Reapplying overrides..."
        # Build args array from override output lines (avoids eval)
        override_args=()
        while IFS= read -r ovline; do
            [[ -z "$ovline" || "$ovline" == \[*\] ]] && continue
            override_args+=("--$ovline")   # e.g. --filesystems=home
        done <<< "$overrides"

        if $DRY_RUN; then
            log "  [dry-run] Would run: flatpak override --user ${override_args[*]} $app_id"
        else
            flatpak override --user "${override_args[@]}" "$app_id" \
                && log "  Overrides applied." \
                || warn "  Failed to apply overrides for $app_id — review manually."
        fi
    fi

    log "  Done: $app_id"
done

log "Migration complete."
