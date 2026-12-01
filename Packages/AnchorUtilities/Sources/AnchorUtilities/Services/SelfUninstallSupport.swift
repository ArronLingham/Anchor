// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

enum SelfUninstallSupport {
    /// Ordinary termination flushes the clipboard and other pending writes.
    /// The app must be gone and its bundle actually in the Trash before
    /// removing the domains and files those writers would otherwise recreate.
    static let script = #"""
    #!/bin/sh
    trap '/bin/rm -f "$0"; /bin/rmdir "$(/usr/bin/dirname "$0")" 2>/dev/null || true' EXIT
    APP="$1"; PID="$2"; APP_ID="$3"; ACCOUNT_HOME="$4"
    case "$APP" in /*.app) ;; *) exit 1 ;; esac
    case "$PID" in ''|*[!0-9]*|0) exit 1 ;; esac
    case "$APP_ID" in ''|'.'|'..'|*[!a-zA-Z0-9.-]*) exit 1 ;; esac
    case "$ACCOUNT_HOME" in /*) ;; *) exit 1 ;; esac
    ACCOUNT_HOME=$(cd -P "$ACCOUNT_HOME" && pwd -P) || exit 1
    [ "$ACCOUNT_HOME" != / ] || exit 1

    while /bin/kill -0 "$PID" 2>/dev/null; do /bin/sleep 0.3; done
    [ -d "$APP" ] && [ ! -L "$APP" ] || exit 1
    FOUND_ID=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist" 2>/dev/null)
    [ "$FOUND_ID" = "$APP_ID" ] || exit 1

    TRASH="$ACCOUNT_HOME/.Trash"
    /bin/mkdir -p "$TRASH" 2>/dev/null || true
    BASE=$(/usr/bin/basename "$APP")
    DEST="$TRASH/$BASE"
    n=2
    while [ -e "$DEST" ] || [ -L "$DEST" ]; do DEST="$TRASH/${BASE%.app} $n.app"; n=$((n+1)); done
    # Finder can offer its normal prompt when a direct Trash move fails.
    if ! /bin/mv -n "$APP" "$DEST" 2>/dev/null || [ -e "$APP" ]; then
        if ! /usr/bin/osascript - "$APP" <<'APPLESCRIPT'
    on run argv
        tell application "Finder" to delete POSIX file (item 1 of argv)
    end run
    APPLESCRIPT
        then
            if [ -d "$APP" ]; then /usr/bin/open "$APP" 2>/dev/null; fi
            exit 1
        fi
    fi
    [ ! -e "$APP" ] && [ ! -L "$APP" ] || exit 1

    /usr/bin/defaults delete "$APP_ID.utilities" 2>/dev/null || true
    /usr/bin/defaults delete "$APP_ID" 2>/dev/null || true
    LIBRARY="$ACCOUNT_HOME/Library"
    /bin/rm -f "$LIBRARY/Preferences/$APP_ID.plist" \
        "$LIBRARY/Preferences/$APP_ID.utilities.plist" \
        "$LIBRARY/HTTPStorages/$APP_ID.binarycookies"
    /bin/rm -rf "$LIBRARY/Saved Application State/$APP_ID.savedState" \
        "$LIBRARY/Application Support/$APP_ID" "$LIBRARY/Caches/$APP_ID" \
        "$LIBRARY/HTTPStorages/$APP_ID"
    """#
}
