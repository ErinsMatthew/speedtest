#!/usr/bin/jq --from-file

{
  source: "Ookla",
  run_id: $run_id,
  timestamp: .timestamp,
  ping: .ping.latency,
  download: ( .download.bandwidth * ( $multi | tonumber ) ),
  upload: ( .upload.bandwidth * ( $multi | tonumber ) ),
  server_id: (.server.id | tostring),
  server_name: .server.name,
  server_location: .server.location
}