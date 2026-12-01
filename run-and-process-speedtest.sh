#!/usr/bin/env bash

set -o nounset

"${HOME}/bin/speedtest.sh" -o || exit 1

"${HOME}/bin/process-results.sh" || exit 1
