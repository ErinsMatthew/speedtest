#!/usr/bin/jq --from-file

{
  source: "Ookla",
  run_id: $run_id,
  timestamp: .timestamp,
  ping: .ping.latency,
  download: ( .download.bandwidth * ( $multi | tonumber ) ),
  upload: ( .upload.bandwidth * ( $multi | tonumber ) ),
  server_id: (if .server.id == null then null else (.server.id | tostring) end),
  server_name: .server.name,
  server_location: .server.location
}