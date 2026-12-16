#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail

# Preserve upload-pages-artifact's normal dotfile exclusions. The three
# published records are the only hidden paths introduced into the upload.
dest=$(mktemp -d "${RUNNER_TEMP:?}/standards-pages.XXXXXX")
tar -C _site --exclude='*/.*' -cf - . | tar -C "$dest" -xf -
install -d "$dest/.well-known"
for name in security.txt ai.txt humans.txt; do
  install -m 0644 "www/.well-known/$name" "$dest/.well-known/$name"
done
echo "path=$dest" >> "${GITHUB_OUTPUT:?}"
