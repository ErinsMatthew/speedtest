#!/usr/bin/jq --from-file

{
  source: "Cloudflare",
  run_id: $run_id,
  timestamp: .version.time | todate,
  ping: .latency_ms.value,
  download: .["90th_percentile_download_speed"].value,
  upload: .["90th_percentile_upload_speed"].value,
  server_id: (.server.id | tostring),
  server_name: .server.name,
  server_location: .server.location
}