# kit (release107, lead 2026-12-15T19:58:35Z): sourced by the kit's unit scripts. When the release folder has the
# opt-in marker fetch-chunked (touch it when build Mac -> Linux downloads stall), copies of stage-rsync.py go first on
# PATH as rsync and scp, so every download from the build Mac is fetched in small chunks and sha256-checked; units the
# scripts start inherit nothing, so each of them sources this again. Log: stage-rsync.log.
if [[ -e @@OUT@@/fetch-chunked ]]; then
  _fp=@@OUT@@/stage-bin; mkdir -p $_fp
  for _n in rsync scp; do cp @@OUT@@/stage-rsync.py $_fp/.$_n.$$ && chmod 755 $_fp/.$_n.$$ && mv -f $_fp/.$_n.$$ $_fp/$_n; done
  case ":$PATH:" in *":$_fp:"*) ;; *) export PATH="$_fp:$PATH" ;; esac
  export AIRC_STAGE_RSYNC_LOG=${AIRC_STAGE_RSYNC_LOG:-@@OUT@@/stage-rsync.log}
  unset _fp _n
fi
