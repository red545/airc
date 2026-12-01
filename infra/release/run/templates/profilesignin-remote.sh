#!/bin/bash
# release088: profilesignin (6bc59750, 0.1.75's headline) on the cut's test build, as the suite runs it
# (scripts/build-app.sh: write then read pass on one data folder, Chromium host rules for the made-up fixture hosts),
# both engines, in front with the UI driver's real clicks (FG=1).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
rc=0
for engine in chromium webkit; do
  data="$PWD/build/psi-$engine"
  rm -rf "$data" "$data-home"; mkdir -p "$data"
  for pass in w r; do
    DATA="$data" FG=1 bash agents-run-script.sh $engine $pass profilesignin \
      "--host-resolver-rules=MAP *.airc-fixture.co.uk 127.0.0.1" --disable-features=HttpsUpgrades || rc=1
  done
done
exit $rc
