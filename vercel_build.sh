#!/bin/bash
set -e

# Require CUSTOM_API_URL from Vercel environment (no hardcoded production fallback).
API_URL="${CUSTOM_API_URL:-}"
API_URL="${API_URL%/}"

if [ -z "$API_URL" ]; then
  echo "[Vercel Build] ERROR: CUSTOM_API_URL environment variable is missing or empty." >&2
  echo "[Vercel Build] Set CUSTOM_API_URL in Vercel Project Settings → Environment Variables." >&2
  exit 1
fi

case "$API_URL" in
  http://*|https://*) ;;
  *)
    echo "[Vercel Build] ERROR: CUSTOM_API_URL must start with http:// or https:// (got: $API_URL)" >&2
    exit 1
    ;;
esac

if echo "$API_URL" | grep -qi "music-api-tq5i\.onrender\.com"; then
  echo "[Vercel Build] ERROR: CUSTOM_API_URL points to the obsolete Render service ($API_URL)." >&2
  echo "[Vercel Build] Update CUSTOM_API_URL to the new live Render API URL." >&2
  exit 1
fi

echo "[Vercel Build] Using CUSTOM_API_URL=$API_URL"

# If flutter is not installed in the Vercel container environment, download Flutter SDK
if ! command -v flutter &> /dev/null; then
  echo "[Vercel Build] Flutter CLI not found in PATH. Downloading Flutter SDK..."
  if [ ! -d "$HOME/flutter" ]; then
    git clone https://github.com/flutter/flutter.git -b stable --depth 1 "$HOME/flutter"
  fi
  export PATH="$PATH:$HOME/flutter/bin"
fi

echo "[Vercel Build] Flutter SDK Info:"
flutter --version

echo "[Vercel Build] Building Flutter Web (Release)..."
flutter config --no-analytics
flutter build web --release --dart-define="CUSTOM_API_URL=$API_URL"

echo "[Vercel Build] Verifying compiled web bundle contains CUSTOM_API_URL..."
if ! grep -qF "$API_URL" build/web/main.dart.js; then
  echo "[Vercel Build] ERROR: Compiled build/web/main.dart.js does not contain $API_URL" >&2
  exit 1
fi
if grep -qEi "https?://music-api-tq5i\.onrender\.com" build/web/main.dart.js; then
  echo "[Vercel Build] ERROR: Compiled build/web/main.dart.js still contains obsolete URL https://music-api-tq5i.onrender.com!" >&2
  exit 1
fi
echo "[Vercel Build] Verified bundle API URL: $API_URL"

echo "[Vercel Build] Ensuring app-ads.txt and robots.txt are in build/web..."
cp web/app-ads.txt build/web/app-ads.txt || cp app-ads.txt build/web/app-ads.txt || true
cp web/robots.txt build/web/robots.txt || true

echo "[Vercel Build] Ensuring delete-account page is in build/web..."
mkdir -p build/web/delete-account
cp web/delete-account/index.html build/web/delete-account/index.html || true

echo "[Vercel Build] Copying vercel.json rewrite rules into build/web..."
cp vercel.json build/web/vercel.json || true

echo "[Vercel Build] Build finished successfully!"
