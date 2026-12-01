#!/usr/bin/jq --from-file

{
  source: "Cloudflare",
  run_id: $run_id,
  timestamp: (
    .version.time
    | if type == "number" then todate
      elif type == "string" then .
      else error("version.time must be a Unix timestamp or ISO 8601 string")
      end
  ),
  ping: .latency_ms.value,
  download: .["90th_percentile_download_speed"].value,
  upload: .["90th_percentile_upload_speed"].value,
  server_id: (if .server.id == null then null else (.server.id | tostring) end),
  server_name: .server.name,
  server_location: .server.location
}