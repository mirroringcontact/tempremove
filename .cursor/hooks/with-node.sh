#!/bin/sh
# Hook entrypoints need Node >= 18. The node on PATH is Homebrew 22.2.0,
# linked against a missing icu4c, and aborts on startup. Cursor's own Node
# is used first so that binary is never executed.
cursor_node="/Applications/Cursor.app/Contents/Resources/app/resources/helpers/node"
if [ -x "$cursor_node" ]; then
  exec "$cursor_node" "$@"
fi

if command -v node >/dev/null 2>&1; then
  exec node "$@"
fi

echo "ECC Cursor hooks need a working Node.js >= 18." >&2
exit 1
