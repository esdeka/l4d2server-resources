#!/bin/bash
#
# Applies variants/<name>/ to the install this script is in.
# Called by runServer.sh on every start when VARIANT is set. Safe to run repeatedly.
#
#   variants/<name>/
#     files/        full-file overrides, copied onto the install root
#     plugins.txt   "enable foo.smx" / "disable bar.smx", one per line
#     cfg/          mirrors left4dead2/cfg/. Each cvar listed here is set in the matching file:
#                   the existing line is replaced, or the line is added at the end.
#     args.txt      extra srcds launch options (read by runServer.sh, not by this script)
#
# Usage: variants/apply.sh <name>
# To test on a copy: ROOT=/path/to/copy variants/apply.sh <name>

set -euo pipefail
export LC_ALL=C

variants_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${ROOT:-$(dirname "$variants_dir")}"
name="${1:-}"
variant="$variants_dir/$name"

if [[ -z "$name" || "$name" == */* || "$name" == .* || ! -d "$variant" ]]; then
    echo "[variant] ERROR: no variant '$name' in $variants_dir" >&2
    exit 1
fi

plugins="$root/left4dead2/addons/sourcemod/plugins"
cfg="$root/left4dead2/cfg"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

# 1. Full-file overrides, first so that plugins.txt and cfg/ can build on them
if [ -d "$variant/files" ]; then
    cp -r "$variant/files/." "$root/"
    echo "[variant] copied files/"
fi

# 2. Plugins
move_plugin() { # <file> <from> <to>
    if [ -f "$2/$1" ]; then
        mkdir -p "$3"
        mv -f "$2/$1" "$3/$1"
        echo "[variant] $action $1"
    elif [ ! -f "$3/$1" ]; then
        echo "[variant] WARNING: cannot $action $1, file not found" >&2
    fi
}

if [ -f "$variant/plugins.txt" ]; then
    while read -r action plugin || [ -n "$action" ]; do
        plugin="${plugin%$'\r'}"
        case "$action" in
            ''|$'\r'|'#'*|//*) ;;
            enable)  move_plugin "$plugin" "$plugins/disabled" "$plugins" ;;
            disable) move_plugin "$plugin" "$plugins" "$plugins/disabled" ;;
            *) echo "[variant] WARNING: plugins.txt: unknown action '$action'" >&2 ;;
        esac
    done < "$variant/plugins.txt"
fi

# 3. Cvars
set_cvars() { # <variant cfg> <target cfg>, prints the new target
    awk '
        # Position of the // comment, ignoring // inside quotes. 0 if none.
        function comment_pos(s,    i, quoted, c) {
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (c == "\"") quoted = !quoted
                else if (!quoted && substr(s, i, 2) == "//") return i
            }
            return 0
        }
        function code(s,    p) {
            p = comment_pos(s)
            if (p) s = substr(s, 1, p - 1)
            gsub(/^[ \t]+|[ \t]+$/, "", s)
            return s
        }
        # Cvar name of a line. "sm_cvar x 1" and "x 1" are the same cvar.
        # exec is a command, so each exec line counts on its own.
        function key(s,    f, n, k) {
            n = split(s, f, /[ \t]+/)
            k = tolower(f[1])
            if (k == "exec") return s
            if (k == "sm_cvar" && n > 1) k = tolower(f[2])
            gsub(/"/, "", k)
            return k
        }
        { cr = sub(/\r$/, "") ? "\r" : "" }
        FILENAME == ARGV[1] {
            line = code($0)
            if (line == "") next
            k = key(line)
            if (!(k in want)) order[++count] = k
            want[k] = line
            next
        }
        {
            eol = cr
            k = key(code($0))
            if (k != "" && k in want) {
                p = comment_pos($0)
                $0 = want[k] (p ? "\t" substr($0, p) : "")
                found[k] = 1
            }
            print $0 eol
        }
        END {
            for (i = 1; i <= count; i++)
                if (!(order[i] in found)) print want[order[i]] eol
        }
    ' "$1" "$2"
}

if [ -d "$variant/cfg" ]; then
    while IFS= read -r -d '' src; do
        rel="${src#"$variant/cfg/"}"
        target="$cfg/$rel"
        if [ ! -f "$target" ]; then
            mkdir -p "$(dirname "$target")"
            : > "$target"
        fi
        set_cvars "$src" "$target" > "$tmp"
        if ! cmp -s "$tmp" "$target"; then
            cat "$tmp" > "$target"
            echo "[variant] updated cfg/$rel"
        fi
    done < <(find "$variant/cfg" -type f -name '*.cfg' -print0)
fi

echo "[variant] '$name' applied"
