#!/usr/bin/env bash
###############################################################################
# hansard-install.sh — install the pinned hansard release to /usr/local/bin
#
# Run by hansard-install.service before every start of hansard.service. Does
# nothing if the pinned version is already there, so a start needs no network.
#
# To upgrade or roll back: change VERSION and SHA256 together, push, wait for
# gitops-sync, then start hansard-install.service and restart hansard.service
# on pancake (see README). The checksum is the
# hansard_<version>_linux_amd64.tar.gz line of the release's checksums.txt.
###############################################################################
set -euo pipefail

VERSION=v0.2.0
# FIXME before the PR: the checksum of the v0.2.0 release. Until it is filled
# in, the check below fails and nothing is installed.
SHA256=REPLACE_WITH_V0_2_0_LINUX_AMD64_SHA256

BIN=/usr/local/bin/hansard

if [[ -x "$BIN" && "$("$BIN" version)" == "hansard $VERSION" ]]; then
  exit 0
fi

archive="hansard_${VERSION}_linux_amd64.tar.gz"
work=$(mktemp -d)
trap 'rm -rf "$work" "$BIN.new"' EXIT

curl -fsSL --retry 3 --max-time 120 -o "$work/$archive" \
  "https://github.com/Mezzle/hansard/releases/download/$VERSION/$archive"
echo "$SHA256  $work/$archive" | sha256sum --check --quiet --strict -
tar -xzf "$work/$archive" -C "$work" hansard

# Rename into place: the old binary may be running.
install -m 0755 "$work/hansard" "$BIN.new"
mv -f "$BIN.new" "$BIN"
echo "installed hansard $VERSION"
