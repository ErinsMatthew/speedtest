#!/usr/bin/jq --from-file

{
  source: "Script",
  run_id: $run_id,
  timestamp: $ts,
  ping: null,
  download: 0,
  upload: 0,
  server_id: null,
  server_name: null,
  server_location: null
}