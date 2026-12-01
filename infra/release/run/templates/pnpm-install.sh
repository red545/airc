#!/bin/bash
cd @@NOTES_TREE@@
node @@PNPM@@ install --filter '@airc/marketing...' --reporter=append-only </dev/null > @@OUT@@/web-install.log 2>&1
echo "rc $?" >> @@OUT@@/web-install.log
