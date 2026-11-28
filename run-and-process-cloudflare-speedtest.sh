#!/usr/bin/env bash

set -o nounset

/home/speedtest/bin/speedtest.sh -c || exit 1

/home/speedtest/bin/process-results.sh || exit 1
