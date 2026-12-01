#!/bin/bash
# kit: the real updater proof @@PREV_VERSION@@ -> @@VERSION@@ (Sparkle, inside update-proof.py's domain guard).
cd @@OUT@@
bash queue-update.sh < /dev/null; rc=$?; echo "$(date -u +%FT%TZ) update proof rc $rc" >> pipeline.log
