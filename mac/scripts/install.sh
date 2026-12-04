#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MAC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Lume Desk.app"
SRC_APP="$MAC_DIR/$APP_NAME"
DST_APP="/Applications/$APP_NAME"

"$SCRIPT_DIR/build-app.sh"

if pgrep -x LumeDesk >/dev/null 2>&1; then
    echo "Encerrando instância anterior do Lume Desk..."
    pkill -x LumeDesk || true
    sleep 1
fi

echo "Instalando em $DST_APP..."
rm -rf "$DST_APP"
ditto "$SRC_APP" "$DST_APP"

echo "Abrindo $DST_APP..."
open "$DST_APP"
