#!/usr/bin/env bash
#
# loghub-cli.sh — shell client for the workflow-loghub HMAC API.
#
# Usage:
#
#   ./loghub-cli.sh --url URL --caller CALLER --secret SECRET <subcommand> [options]
#
# Global flags (required for every call):
#
#   --url URL          loghub base URL, e.g. http://gateway:8080
#   --caller CALLER    caller ID registered in callers.yml
#   --secret SECRET    64-hex-char HMAC secret for that caller
#   --timeout SECS     curl max-time (default: 600)
#
# Submit a job and stream the zip:
#
#   ./loghub-cli.sh --url URL --caller C --secret S submit \
#     --flow-id 14473 --job-id 100036983 \
#     --start "2026-04-28 05:05:37" \
#     --end   "2026-04-28 05:09:33"
#
#   -o handling (applies to both submit and download):
#     (omit)   auto-name from server Content-Disposition header (like curl -OJ)
#     -o FILE  save to FILE
#
# Re-download by cache_key (no ADB lookup, just OSS read):
#
#   ./loghub-cli.sh --url URL --caller C --secret S download \
#     --cache-key 14473_100036983_87622151
#
# Get the raw flow log for a stuck/long-running task (no zip, text/plain):
#
#   ./loghub-cli.sh --url URL --caller C --secret S flowlog \
#     --exec-id 89522291 --flow-id 5045
#
# Submit by exec_id + flow_id + job_id (no start/end time needed):
#
#   ./loghub-cli.sh --url URL --caller C --secret S submit-by-exec \
#     --exec-id 89994284 --flow-id 7416 --job-id 100023677
#
# Exit codes — scripts can branch on these to decide retry policy:
#   0   success
#   1   generic / network / malformed input
#   2   401 unauthorized           (signature, timestamp, or caller invalid)
#   3   404 not found              (no matching job, or cache_key absent)
#   4   409 ambiguous              (multiple matches; narrow time range)
#   5   410 scheduler log expired  (job too old; the 7-day shared-disk window passed)
#   6   503 server busy            (concurrency queue full; retry after backoff)

set -euo pipefail

# ---------------------------------------------------------- usage ----------

usage() {
  sed -n '/^# Usage:/,/^# Exit codes:/p' "$0" | sed 's/^# \?//'
  echo
  echo "subcommands: submit | submit-by-exec | download | flowlog | help"
  exit 1
}

# ---------------------------------------------------------- preflight ------

require() {
  command -v "$1" >/dev/null 2>&1 \
    || { echo "ERROR: '$1' not on PATH" >&2; exit 1; }
}
require curl
require openssl

# ---------------------------------------------------------- global flags ---

LOGHUB_URL=""
LOGHUB_CALLER=""
LOGHUB_SECRET=""
LOGHUB_TIMEOUT_SECONDS=600

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url)     LOGHUB_URL="$2";              shift 2 ;;
    --caller)  LOGHUB_CALLER="$2";           shift 2 ;;
    --secret)  LOGHUB_SECRET="$2";           shift 2 ;;
    --timeout) LOGHUB_TIMEOUT_SECONDS="$2";  shift 2 ;;
    submit|submit-by-exec|download|flowlog|help|-h|--help) break ;;
    *) echo "ERROR: unknown global option: $1" >&2; usage ;;
  esac
done

[[ -z "$LOGHUB_URL" ]]    && { echo "ERROR: --url is required"    >&2; usage; }
[[ -z "$LOGHUB_CALLER" ]] && { echo "ERROR: --caller is required" >&2; usage; }
[[ -z "$LOGHUB_SECRET" ]] && { echo "ERROR: --secret is required" >&2; usage; }

# ---------------------------------------------------------- core fire ------

# Sign + send + dispatch on response. Args:
#   $1 METHOD          GET or POST
#   $2 path_and_query  e.g. /api/workflow-logs?cache_key=foo
#   $3 body            raw bytes for POST; empty string "" for GET
#   $4 out_file        zip is written here on 2xx
fire() {
  local method="$1"
  local path_and_query="$2"
  local body="$3"
  local out_file="$4"

  # --- compute signature ---------------------------------------------------
  local ts body_hash string_to_sign sig
  ts=$(date +%s)
  # printf '%s' avoids the trailing newline that `echo` adds; we need exact bytes
  # because the server hashes exactly what it received over the wire.
  body_hash=$(printf '%s' "$body" \
                | openssl dgst -sha256 -hex | awk '{print $2}')
  string_to_sign=$(printf '%s\n%s\n%s\n%s' \
                          "$method" "$path_and_query" "$ts" "$body_hash")
  sig=$(printf '%s' "$string_to_sign" \
          | openssl dgst -sha256 -mac HMAC -macopt key:"$LOGHUB_SECRET" -hex \
          | awk '{print $2}')

  local url="$LOGHUB_URL$path_and_query"

  # --- send ----------------------------------------------------------------
  local tmp_body tmp_status tmp_headers
  tmp_body=$(mktemp); tmp_status=$(mktemp); tmp_headers=$(mktemp)
  trap 'rm -f "$tmp_body" "$tmp_status" "$tmp_headers"' RETURN

  local -a curl_args
  curl_args=(
    -sS
    --max-time "$LOGHUB_TIMEOUT_SECONDS"
    -H "X-Loghub-Caller: $LOGHUB_CALLER"
    -H "X-Loghub-Timestamp: $ts"
    -H "X-Loghub-Signature: $sig"
    -w '%{http_code}'
    -D "$tmp_headers"
    -o "$tmp_body"
  )
  # Use --data-binary @<tmpfile> via stdin tempfile so this works on old curl
  # (<7.43, where --data-raw doesn't exist — e.g. CentOS 7 ships curl 7.29.0).
  # Both --data-raw "$body" and --data-binary "@$tmp_body_in" send the bytes
  # exactly as-is without @-prefix interpretation, so behavior is identical.
  local tmp_body_in; tmp_body_in=$(mktemp)
  trap 'rm -f "$tmp_body" "$tmp_status" "$tmp_headers" "$tmp_body_in"' RETURN
  if [[ "$method" == "POST" ]]; then
    printf '%s' "$body" > "$tmp_body_in"
    curl_args+=(-X POST -H "Content-Type: application/json" --data-binary "@$tmp_body_in")
  fi

  if ! curl "${curl_args[@]}" "$url" > "$tmp_status"; then
    echo "ERROR: curl failed (network / TLS / timeout)" >&2
    LAST_STATUS=0
    return
  fi

  LAST_STATUS=$(cat "$tmp_status")

  # --- dispatch on status --------------------------------------------------
  if [[ "$LAST_STATUS" =~ ^2 ]]; then
    local size; size=$(wc -c <"$tmp_body" | tr -d ' ')
    if [[ -n "$out_file" ]]; then
      mv "$tmp_body" "$out_file"
      echo "ok: HTTP $LAST_STATUS, $size bytes → $out_file"
    else
      # auto-name from Content-Disposition (mimics curl -OJ)
      local cd_filename
      cd_filename=$(grep -i 'content-disposition' "$tmp_headers" \
                    | sed 's/.*filename="\([^"]*\)".*/\1/' \
                    | tr -d '\r\n')
      mv "$tmp_body" "./$cd_filename"
      echo "ok: HTTP $LAST_STATUS, $size bytes → $cd_filename"
    fi
  else
    echo "ERROR: HTTP $LAST_STATUS" >&2
    if [[ -s "$tmp_body" ]]; then
      echo "  body: $(cat "$tmp_body")" >&2
    fi
  fi
}

status_to_exit() {
  case "$1" in
    2*) echo 0 ;;
    401) echo 2 ;;
    404) echo 3 ;;
    409) echo 4 ;;
    410) echo 5 ;;
    503) echo 6 ;;
    *)   echo 1 ;;
  esac
}

# ---------------------------------------------------------- submit ---------

cmd_submit() {
  local flow_id="" job_id="" start="" end="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --flow-id)  flow_id="$2"; shift 2 ;;
      --job-id)   job_id="$2";  shift 2 ;;
      --start)    start="$2";   shift 2 ;;
      --end)      end="$2";     shift 2 ;;
      -o|--out)   out="$2";     shift 2 ;;
      -h|--help)  usage ;;
      *) echo "ERROR: unknown arg: $1" >&2; usage ;;
    esac
  done
  if [[ -z "$flow_id" || -z "$job_id" || -z "$start" || -z "$end" ]]; then
    echo "submit needs: --flow-id N --job-id N --start 'YYYY-MM-DD HH:MM:SS' --end '...' [-o out.zip]" >&2
    usage
  fi

  local body
  body=$(printf '{"flow_id":%s,"job_id":%s,"job_start_time":"%s","job_end_time":"%s"}' \
                "$flow_id" "$job_id" "$start" "$end")
  fire POST "/api/workflow-logs" "$body" "$out"
  exit "$(status_to_exit "$LAST_STATUS")"
}

# ---------------------------------------------------------- download -------

cmd_download() {
  local cache_key="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --cache-key) cache_key="$2"; shift 2 ;;
      -o|--out)    out="$2";       shift 2 ;;
      -h|--help)   usage ;;
      *) echo "ERROR: unknown arg: $1" >&2; usage ;;
    esac
  done
  if [[ -z "$cache_key" ]]; then
    echo "download needs: --cache-key {flow}_{job}_{exec} [-o retry.zip]" >&2
    usage
  fi
  fire GET "/api/workflow-logs/download?cache_key=$cache_key" "" "$out"
  exit "$(status_to_exit "$LAST_STATUS")"
}

# ---------------------------------------------------------- flowlog --------

cmd_flowlog() {
  local exec_id="" flow_id="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --exec-id) exec_id="$2"; shift 2 ;;
      --flow-id) flow_id="$2"; shift 2 ;;
      -o|--out)  out="$2";     shift 2 ;;
      -h|--help) usage ;;
      *) echo "ERROR: unknown arg: $1" >&2; usage ;;
    esac
  done
  if [[ -z "$exec_id" || -z "$flow_id" ]]; then
    echo "flowlog needs: --exec-id N --flow-id N [-o out.log]" >&2
    usage
  fi
  # Auto-name matches the server's Content-Disposition filename when -o is omitted.
  [[ -z "$out" ]] && out="./${exec_id}_${flow_id}.log"
  fire GET "/api/workflow-logs/flowlog?exec_id=${exec_id}&flow_id=${flow_id}" "" "$out"
  exit "$(status_to_exit "$LAST_STATUS")"
}

# ---------------------------------------------------------- submit-by-exec --

cmd_submit_by_exec() {
  local exec_id="" flow_id="" job_id="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --exec-id) exec_id="$2"; shift 2 ;;
      --flow-id) flow_id="$2"; shift 2 ;;
      --job-id)  job_id="$2";  shift 2 ;;
      -o|--out)  out="$2";     shift 2 ;;
      -h|--help) usage ;;
      *) echo "ERROR: unknown arg: $1" >&2; usage ;;
    esac
  done
  if [[ -z "$exec_id" || -z "$flow_id" || -z "$job_id" ]]; then
    echo "submit-by-exec needs: --exec-id N --flow-id N --job-id N [-o out.zip]" >&2
    usage
  fi
  fire GET "/api/workflow-logs/submit-by-exec?exec_id=${exec_id}&flow_id=${flow_id}&job_id=${job_id}" "" "$out"
  exit "$(status_to_exit "$LAST_STATUS")"
}

# ---------------------------------------------------------- dispatch -------

[[ $# -lt 1 ]] && usage
cmd="$1"; shift || true
case "$cmd" in
  submit)          cmd_submit         "$@" ;;
  submit-by-exec)  cmd_submit_by_exec "$@" ;;
  download)        cmd_download       "$@" ;;
  flowlog)         cmd_flowlog        "$@" ;;
  -h|--help|help)  usage ;;
  *) echo "ERROR: unknown subcommand: $cmd" >&2; usage ;;
esac
