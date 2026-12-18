#!/usr/bin/env bash
# Gera o Arara Music para iPhone/iPad (.ipa sem assinatura).
# Precisa de um Mac com Xcode, Rust e o Qt 6.8 para iOS: veja LEIA-ME.md.
#
#   QT_IOS=~/Qt/6.8.3/ios packaging/ios/build.sh
#
# Saída: dist/Arara-Music-<versão>-iOS.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
QT_IOS="${QT_IOS:-$HOME/Qt/6.8.3/ios}"
# O Qt do Mac (ferramentas moc, rcc, qmlcachegen...) ao lado do Qt para iOS.
QT_HOST="${QT_HOST:-$(dirname "$QT_IOS")/macos}"
BUILD="${BUILD:-$ROOT/build/ios}"
TARGET="${RUST_TARGET:-aarch64-apple-ios}"
VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-16.0}"

[ -x "$QT_IOS/bin/qmake" ] || { echo "Qt para iOS não encontrado em $QT_IOS (defina QT_IOS)"; exit 1; }
command -v xcodebuild >/dev/null || { echo "Precisa do Xcode (xcodebuild)"; exit 1; }
rustup target add "$TARGET" >/dev/null

echo "== 1/3 Rust (libarara_ios.a) para $TARGET"
mkdir -p "$BUILD/cxxqt"
# cxx-qt exporta os inicializadores (módulo QML e .qrc) como objetos para o
# Xcode ligar; sem isso o QML do app não seria encontrado.
env QMAKE="$QT_IOS/bin/qmake" \
    CXX_QT_EXPORT_DIR="$BUILD/cxxqt" \
    "CXX_QT_EXPORT_CRATE_arara-ios=1" \
    cargo build --release --locked --target "$TARGET" -p arara-ios \
    --manifest-path "$ROOT/Cargo.toml"
RUST_LIB="$ROOT/target/$TARGET/release/libarara_ios.a"
[ -f "$RUST_LIB" ] || { echo "faltou $RUST_LIB"; exit 1; }

echo "== 2/3 Projeto Xcode (Qt + app)"
"$QT_IOS/bin/qt-cmake" -G Xcode \
    -S "$ROOT/packaging/ios" -B "$BUILD/xcode" \
    -DQT_HOST_PATH="$QT_HOST" \
    -DARARA_RUST_LIB="$RUST_LIB" \
    -DARARA_CXXQT_EXPORT="$BUILD/cxxqt" \
    -DCMAKE_OSX_ARCHITECTURES=arm64
cmake --build "$BUILD/xcode" --config Release -- \
    -sdk iphoneos CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO -quiet

echo "== 3/3 .ipa"
APP="$(find "$BUILD/xcode" -path '*Release-iphoneos/AraraMusic.app' -maxdepth 4 -type d | head -1)"
[ -d "$APP" ] || { echo "AraraMusic.app não foi gerado"; exit 1; }
rm -rf "$BUILD/Payload" && mkdir -p "$BUILD/Payload" "$ROOT/dist"
cp -R "$APP" "$BUILD/Payload/"
# Assinatura ad-hoc ("-"): o app continua sem conta Apple, mas o binário
# ganha uma assinatura de código. AltStore/Sideloadly trocam por a do Apple ID
# do usuário; sem nenhuma assinatura, alguns deles recusam o .ipa.
codesign --force --sign - --timestamp=none --generate-entitlement-der "$BUILD/Payload/AraraMusic.app"
codesign --verify --verbose "$BUILD/Payload/AraraMusic.app"
IPA="$ROOT/dist/Arara-Music-$VERSION-iOS.ipa"
rm -f "$IPA"
(cd "$BUILD" && zip -qry "$IPA" Payload)
du -h "$IPA"
echo "Pronto: $IPA (sem assinatura: instale com AltStore, Sideloadly ou assine com a sua conta Apple)"
