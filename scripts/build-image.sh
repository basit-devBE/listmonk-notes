#!/usr/bin/env bash
# Builds a listmonk image from a copied source dir, using that dir's own Dockerfile
# and entrypoint, without rebuilding the frontend: set ADMIN_DIST to an already built
# static/admin/dist if the source dir doesn't have one.
# Usage: build-image.sh <src-dir> <image-tag>
set -euo pipefail
SRC=$(realpath "$1"); TAG=$2
[ -d "$SRC/static/admin/dist" ] || cp -a "${ADMIN_DIST:?set ADMIN_DIST to a built static/admin/dist}" "$SRC/static/admin/dist"
cd "$SRC"
CGO_ENABLED=0 go build -o listmonk -ldflags="-s -w" ./cmd
"$(go env GOPATH)/bin/stuffbin" -a stuff -in listmonk -out listmonk config.toml.sample schema.sql queries:/queries permissions.json \
  static/public:/public static/admin/views:/admin/views static/admin/partials:/admin/partials \
  static/admin/dist:/admin/static static/admin/i18n.txt:/admin/i18n.txt static/email-templates i18n:/i18n >/dev/null
CTX=$(mktemp -d "${TMPDIR:-/tmp}/lmtest-img-XXXX")
cp listmonk Dockerfile docker-entrypoint.sh config.toml.sample "$CTX/"
docker build -q -t "$TAG" "$CTX"
