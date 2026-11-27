#!/usr/bin/env bash
# Runs every check against one image, as the default user and as PUID/PGID 1000.
# Usage: run-all.sh <image> [subscribers]
cd "$(dirname "$0")"
IMG=$1; N=${2:-3000}
for u in default 1000; do
  echo "######## $IMG user=$u"
  echo "--- 5 stops mid-campaign"; ./rolling-stop.sh "$IMG" $u $N 5 | grep -v '      log:'
  echo "--- slow drain (rate 50), 2 stops"; RATE=50 ./rolling-stop.sh "$IMG" $u $N 2 | grep -v '      log:'
  echo "--- frozen mail server"; ./slow-shutdown.sh "$IMG" $u $N
  echo "--- startup window"; ./startup-window.sh "$IMG" $u 1000
done
