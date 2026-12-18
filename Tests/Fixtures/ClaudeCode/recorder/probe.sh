#!/bin/bash
# Flag-validation probes that need no model call.
CLAUDE_BIN=${CLAUDE_BIN:-$(command -v claude)}
# Never the user's own config: an unset CFG would make claude fall back to ~/.claude.
CFG=${CFG:-$(mktemp -d)} || exit 1
[ -d "$CFG" ] || { echo "CFG is not a folder: $CFG" >&2; exit 1; }
C() { env -i HOME="$HOME" PATH=/usr/bin:/bin TMPDIR="$TMPDIR" DISABLE_AUTOUPDATER=1 CLAUDE_CONFIG_DIR="$CFG" "$CLAUDE_BIN" "$@"; }
echo '--- stream-json without --verbose'; echo '' | C -p --input-format stream-json --output-format stream-json 2>&1 | head -3
echo '--- replay without stream-json input'; C -p --output-format stream-json --verbose --replay-user-messages "hi" 2>&1 | cut -c1-200 | head -3
echo '--- not-json line'; printf 'not json\n' | C -p --input-format stream-json --output-format stream-json --verbose 2>&1 | cut -c1-300 | head -5
echo '--- --session-id already used'; echo '' | C -p --input-format stream-json --output-format stream-json --verbose --session-id 11111111-2222-4333-8444-555555555555 2>&1 | cut -c1-300 | head -3
echo '--- empty stdin, exit code'; echo -n '' | C -p --input-format stream-json --output-format stream-json --verbose >/dev/null 2>&1; echo "rc=$?"
