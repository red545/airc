# kit (release107, lead 2026-12-15T19:58:35Z): sourced by the kit's unit scripts. Copies of stage-rsync.py go first on
# PATH as rsync and scp; with the marker fetch-chunked every download from the build Mac is fetched in small chunks and
# sha256-checked; units the scripts start inherit nothing, so each of them sources this again. Log: stage-rsync.log.
# kitfix6: installed whenever the folder has stage-rsync.py; it then decides per download (AIRC_FETCH_DIR): chunked
# with the marker, the real program with fetch-plain, else a cached 4 MB probe stream picks (a stall writes the
# marker itself) and plain downloads run with a stall watchdog that falls back to chunked.
if [[ -e @@OUT@@/stage-rsync.py ]]; then
  export AIRC_FETCH_DIR=@@OUT@@
  _fp=@@OUT@@/stage-bin; mkdir -p $_fp
  for _n in rsync scp; do cp @@OUT@@/stage-rsync.py $_fp/.$_n.$$ && chmod 755 $_fp/.$_n.$$ && mv -f $_fp/.$_n.$$ $_fp/$_n; done
  case ":$PATH:" in *":$_fp:"*) ;; *) export PATH="$_fp:$PATH" ;; esac
  export AIRC_STAGE_RSYNC_LOG=${AIRC_STAGE_RSYNC_LOG:-@@OUT@@/stage-rsync.log}
  unset _fp _n
fi
