#!/usr/bin/env bash

set -o nounset

/home/speedtest/bin/speedtest.sh -o -x 34326

/home/speedtest/bin/process-results.sh
