#!/bin/bash
# release088: wait for quiet/relink markers to clear, then the gate pipeline (test build → dev001 → release001).
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
cd @@OUT@@
s=@@STATUS@@
while [[ -e $s/quiet-pending || -e $s/relink-pending ]]; do sleep 30; done
echo "$(date -u +%FT%TZ) markers clear; gate pipeline start" >> pipeline.log
exec bash pipeline-gate.sh < /dev/null
