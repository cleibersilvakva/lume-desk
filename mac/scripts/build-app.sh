#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MAC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Lume Desk.app"
APP_PATH="$MAC_DIR/$APP_NAME"
SIGN_IDENTITY="${SIGN_IDENTITY:-Lume Desk Local}"

cd "$MAC_DIR"

echo "Compilando LumeDesk (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/LumeDesk"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Erro: binário não encontrado em $BIN_PATH" >&2
    exit 1
fi

echo "Montando $APP_NAME..."
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BIN_PATH" "$APP_PATH/Contents/MacOS/LumeDesk"
cp "$MAC_DIR/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
printf 'APPL????' > "$APP_PATH/Contents/PkgInfo"

ACTUAL_IDENTITY="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
    ACTUAL_IDENTITY="$SIGN_IDENTITY"
    echo "Assinando com o certificado \"$ACTUAL_IDENTITY\"..."
else
    echo "Aviso: certificado \"$SIGN_IDENTITY\" não encontrado no Acesso às Chaves."
    echo "       Usando assinatura ad-hoc (-): o macOS pode esquecer permissões ao recompilar."
    echo "       Veja mac/README.md para criar o certificado \"$SIGN_IDENTITY\" uma única vez."
fi

codesign --force --sign "$ACTUAL_IDENTITY" --identifier com.lumedesk.mac "$APP_PATH"
echo "Pronto: $APP_PATH"
