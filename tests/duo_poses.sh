#!/bin/bash
# Each time the UI test asks, photographs both of the Duo's screens closed, open and turned, then closes it again.
# duo_poses.sh <udid> <fold helper> <pictures folder>
U=$1; FOLD=$2; OUT=$3
fold() { xcrun simctl spawn "$U" "$FOLD" "$@"; }
shot() { for d in 1 3; do xcrun simctl io "$U" screenshot --display=$d "$OUT/$1-screen$d.png" > /dev/null 2>&1; done; }
mkdir -p /tmp/ask /tmp/done
while true; do
  for ask in /tmp/ask/*; do
    [ -e "$ask" ] || continue
    n=$(basename "$ask")
    shot "$n-closed"
    fold angle 180; sleep 6; shot "$n-open"
    fold turn landscape-left; sleep 4; shot "$n-turned"
    fold turn portrait; sleep 2; fold angle 0; sleep 5
    mv "$ask" "/tmp/done/$n"
  done
  sleep 1
done
