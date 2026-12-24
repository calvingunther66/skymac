#!/bin/sh
# Runs the tests, and refuses an import that Package.swift does not declare.
# SKYMAC_SPEECH_TEST=1 also transcribes a synthesized voice, which takes about 15 s.
set -eu
cd "$(dirname "$0")/.."
exec swift test --explicit-target-dependency-import-check error "$@"
