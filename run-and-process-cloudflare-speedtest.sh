#!/usr/bin/env bash

set -o nounset

"${HOME}/bin/speedtest.sh" -c || exit 1

"${HOME}/bin/process-results.sh" || exit 1
