#!/usr/bin/env bash
# Regenerates protobuf code for every implementation from /protocol/proto.
# Requires: protoc + protoc-gen-swift (brew install protobuf swift-protobuf), npm.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROTO="$ROOT/protocol/proto"
FILES=$(cd "$PROTO" && ls farhand/v1/*.proto)

( cd "$ROOT/protocol/tools" && [ -d node_modules ] || npm install --silent )
ES_PLUGIN="$ROOT/protocol/tools/node_modules/.bin/protoc-gen-es"

# JS (Node reference tools)
rm -rf "$ROOT/protocol/tools/gen" && mkdir -p "$ROOT/protocol/tools/gen"
(cd "$PROTO" && protoc --plugin=protoc-gen-es="$ES_PLUGIN" \
  --es_out="$ROOT/protocol/tools/gen" --es_opt=target=js+dts,import_extension=js $FILES)

# TS (Worker)
rm -rf "$ROOT/worker/src/gen" && mkdir -p "$ROOT/worker/src/gen"
(cd "$PROTO" && protoc --plugin=protoc-gen-es="$ES_PLUGIN" \
  --es_out="$ROOT/worker/src/gen" --es_opt=target=ts,import_extension=none $FILES)

# Swift (FarhandCore)
SWIFT_OUT="$ROOT/apple/Packages/FarhandCore/Sources/FarhandCore/Protocol/Generated"
rm -rf "$SWIFT_OUT" && mkdir -p "$SWIFT_OUT"
(cd "$PROTO" && protoc --swift_out="$SWIFT_OUT" --swift_opt=Visibility=Public,FileNaming=PathToUnderscores $FILES)

node "$ROOT/protocol/tools/gen-swift-hid.mjs"
echo "codegen ok"
