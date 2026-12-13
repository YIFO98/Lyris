#!/usr/bin/env bash
# Round trip of scripts/update-tool.swift with throwaway keys: the manifest
# and verify steps the release workflow runs, without publishing anything.
#
#   scripts/update-tool-check.sh [output folder]
#
# Prints UPDATE-TOOL-CHECK OK, or says which step went wrong. The keys are
# made here, used here and never printed.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="${1:-.build/update-tool-check}"
rm -rf "$OUT"
mkdir -p "$OUT"

# Compiled once: every `swift scripts/update-tool.swift` would compile again.
swiftc -O scripts/update-tool.swift -o "$OUT/update-tool"
tool="$OUT/update-tool"

keys="$("$tool" keygen)"
private="$(printf '%s\n' "$keys" | sed -n 's/^LYRIS_UPDATE_PRIVATE_KEY=//p')"
public="$(printf '%s\n' "$keys" | sed -n 's/^LYRIS_UPDATE_PUBLIC_KEY=//p')"
other="$("$tool" keygen | sed -n 's/^LYRIS_UPDATE_PUBLIC_KEY=//p')"
[ -n "$private" ] && [ -n "$public" ] && [ -n "$other" ] || { echo "UPDATE-TOOL-CHECK FAILED: keygen"; exit 1; }

stable="$OUT/Lyris-9.9.0.zip"
beta="$OUT/Lyris-9.9.1-beta.1.zip"
printf 'a stable archive' > "$stable"
printf 'a beta archive, a little longer' > "$beta"

failed=""
must() { "$@" >/dev/null 2>&1 || failed="$failed [$1]"; }
must_fail() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then failed="$failed [$name]"; fi; }

# A stable release, signed.
must env LYRIS_UPDATE_PRIVATE_KEY="$private" "$tool" manifest --version v9.9.0 --zip "$stable" \
  --base-url https://updates.example --output "$OUT/latest.json" --require-signature
must "$tool" verify --zip "$stable" --manifest "$OUT/latest.json" --version 9.9.0 --public-key "$public"
must_fail "another key is accepted" \
  "$tool" verify --zip "$stable" --manifest "$OUT/latest.json" --version 9.9.0 --public-key "$other"
must_fail "a changed archive is accepted" \
  "$tool" verify --zip "$beta" --manifest "$OUT/latest.json" --version 9.9.0 --public-key "$public"

# A beta after it: the manifest keeps the stable entry beside the beta one.
must env LYRIS_UPDATE_PRIVATE_KEY="$private" "$tool" manifest --version 9.9.1-beta.1 --zip "$beta" \
  --existing-manifest "$OUT/latest.json" --output "$OUT/latest-beta.json" --require-signature
must "$tool" verify --zip "$beta" --manifest "$OUT/latest-beta.json" --version 9.9.1-beta.1 --public-key "$public"
must "$tool" verify --zip "$stable" --manifest "$OUT/latest-beta.json" --version 9.9.0 --public-key "$public"
must_fail "a version the manifest does not have is accepted" \
  "$tool" verify --zip "$stable" --manifest "$OUT/latest-beta.json" --version 9.9.2 --public-key "$public"

# No private key: refused when a signature is required, unsigned otherwise,
# and an unsigned manifest does not pass for a build that carries a key.
must_fail "an unsigned manifest is written though a signature is required" \
  env -u LYRIS_UPDATE_PRIVATE_KEY "$tool" manifest --version 9.9.0 --zip "$stable" \
  --output "$OUT/unsigned-required.json" --require-signature
must env -u LYRIS_UPDATE_PRIVATE_KEY "$tool" manifest --version 9.9.0 --zip "$stable" --output "$OUT/unsigned.json"
must_fail "an unsigned manifest passes with a public key" \
  "$tool" verify --zip "$stable" --manifest "$OUT/unsigned.json" --version 9.9.0 --public-key "$public"

if grep -q "$private" "$OUT"/*.json; then failed="$failed [the private key is in a manifest]"; fi

if [ -n "$failed" ]; then
  echo "UPDATE-TOOL-CHECK FAILED:$failed"
  exit 1
fi
echo "UPDATE-TOOL-CHECK OK"
