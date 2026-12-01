# shellcheck shell=bash
# kit: upload config for scripts/release/upload.sh (AIRC_PUBLIC_UPLOAD_CONFIG). No secret values here: it sources the
# operator's secrets file. That file's AIRC_VERCEL_PROJECT_DIR pointed into artifacts/ and was deleted on 1 Dec; when it
# is missing, an empty folder under tools/ is used (vercel blob put authenticates with BLOB_READ_WRITE_TOKEN; release088
# published 0.1.76 that way).
source @@SECRETS@@/public-release.env
if [[ -z ${AIRC_VERCEL_PROJECT_DIR:-} || ! -d $AIRC_VERCEL_PROJECT_DIR ]]; then
  export AIRC_VERCEL_PROJECT_DIR=@@TOOLS@@/releasekit/vercel-cwd
fi
