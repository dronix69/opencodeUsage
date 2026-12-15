#!/bin/sh
# Print one JSON line with local OpenCode spending for today, the last 7 days
# (including today), and this month. Reads opencode.db in read-only mode.
#
# Windows are computed from per-message timestamps, so a session that spans
# several days is attributed to the day the tokens were actually spent.
# The 7-day window matches the usage dashboard view.
# Cache read/write tokens are included in the totals because they are part of
# the real consumption.
#
# Env:
#   OPENCODE_DATA_DIR  data directory (default: $XDG_DATA_HOME/opencode or ~/.local/share/opencode)
set -u
umask 077

data_dir="${OPENCODE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode}"
db="$data_dir/opencode.db"
now=$(date +%s)

fail() {
    jq -cn --arg reason "$1" --arg msg "$2" --argjson now "$now" \
        '{status: "error", reason: $reason, error: $msg, captured_at: $now}'
    exit 0
}

# Keep only plain non-negative numbers; anything else becomes 0.
num() {
    case "${1:-}" in
        ''|*[!0-9.]*) echo 0 ;;
        *) echo "$1" ;;
    esac
}

# OpenCode Go usage limits, read from the subscription API with the key stored
# in auth.json. Returns a compact JSON object; never prints the key.
fetch_go_limits() {
    auth_file="$data_dir/auth.json"
    [ -f "$auth_file" ] || { echo '{"available":false,"reason":"no_key"}'; return; }
    command -v curl >/dev/null 2>&1 || { echo '{"available":false,"reason":"no_curl"}'; return; }
    command -v jq >/dev/null 2>&1 || { echo '{"available":false,"reason":"no_jq"}'; return; }
    api_key=$(jq -r '."opencode-go".key // empty' "$auth_file" 2>/dev/null)
    [ -n "$api_key" ] || { echo '{"available":false,"reason":"no_key"}'; return; }
    cfg=$(mktemp) || { echo '{"available":false,"reason":"error"}'; return; }
    chmod 600 "$cfg" 2>/dev/null
    printf 'header = "Authorization: Bearer %s"\n' "$api_key" > "$cfg"
    raw=$(curl -sS -K "$cfg" --max-time 10 "https://opencode.ai/zen/go/v1/usage" 2>/dev/null)
    rm -f "$cfg"
    api_key=""
    [ -n "$raw" ] || { echo '{"available":false,"reason":"error"}'; return; }
    echo "$raw" | jq -c 'if .usage then {available:true, rolling:.usage.rolling, weekly:.usage.weekly, monthly:.usage.monthly} else {available:false, reason:"error"} end' 2>/dev/null \
        || echo '{"available":false,"reason":"error"}'
}

[ -f "$db" ] || fail db_missing "OpenCode database not found at $db."
command -v sqlite3 >/dev/null 2>&1 || fail no_sqlite "sqlite3 is not installed."
command -v jq >/dev/null 2>&1 || fail no_jq "jq is not installed."

# OpenCode migrated to the session_v2 schema: new messages are written to
# session_message (role lives in the type column, tokens under model.*), and
# the legacy message table stops receiving writes. Fall back to the legacy
# table on databases that have not been migrated yet.
msg_table="message"
role_filter="json_extract(data, '\$.role') = 'assistant'"
provider_expr="json_extract(data, '\$.providerID')"
model_expr="json_extract(data, '\$.modelID')"
schema_v2=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" \
    "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'session_message';" 2>/dev/null)
if [ "${schema_v2:-0}" = "1" ]; then
    msg_table="session_message"
    role_filter="type = 'assistant'"
    provider_expr="json_extract(data, '\$.model.providerID')"
    model_expr="json_extract(data, '\$.model.id')"
fi

# OpenCode writes the cost on each message, but since v2.2 it stores 0 even for
# paid models, so estimate the missing cost from token counts and the models.dev
# catalog OpenCode caches in the kv table (prices are USD per million tokens).
# Messages that do record a cost keep using it, so nothing changes for them.
used_models=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" \
    "SELECT DISTINCT coalesce($provider_expr, 'local') || '::' || coalesce($model_expr, '') FROM $msg_table WHERE $role_filter;" 2>/dev/null)
# OpenCode has used several catalog layouts:
#   v2: kv value is JSON with the provider map under .body and prices under
#       models.<model>.cost.text.*.price.
#   v7: kv value is JSON whose .base is gzip+base64 of an array of providers;
#       each model's cost is an array of per-tier price objects.
catalog_value=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" \
    "SELECT value FROM kv WHERE key LIKE 'models-dev:v%:catalog' ORDER BY time_updated DESC LIMIT 1;" 2>/dev/null)
catalog=""
if [ -n "$catalog_value" ]; then
    catalog_b64=$(printf '%s' "$catalog_value" | jq -r \
        'if type == "object" and (.base | type) == "string" then .base else empty end' 2>/dev/null)
    if [ -n "$catalog_b64" ] && command -v base64 >/dev/null 2>&1 && command -v gzip >/dev/null 2>&1; then
        catalog=$(printf '%s' "$catalog_b64" | base64 -d 2>/dev/null | gzip -dc 2>/dev/null)
    elif [ -z "$catalog_b64" ]; then
        catalog=$(printf '%s' "$catalog_value" | jq -c '.body // .' 2>/dev/null)
    fi
fi
prices_json=$(printf '%s' "$catalog" | jq -Rs --arg rows "$used_models" '
    (fromjson? // {}) as $c
    | reduce ($rows | split("\n")[] | select(length > 0)) as $key ({};
        ($key | index("::")) as $i
        | if $i == null then .
          else ($key[:$i]) as $prov
          | ($key[$i + 2:]) as $model
          | (if ($c | type) == "array" then
                (first($c[]
                    | select((.info.id // .id // "") == $prov)
                    | (.models // [])[]
                    | select((.id // .modelID // "") == $model)) // {}) as $m
                | ($m.cost[0] // {}) as $price
                | {
                    i: ($price.input // 0),
                    cr: ($price.cache.read // $price.input // 0),
                    cw: ($price.cache.write // $price.input // 0),
                    o: ($price.output // 0),
                    r: ($price.reasoning // $price.output // 0)
                  }
             else
                (($c[$prov] // {}) | (.models // {}) | (.[$model] // {}) | (.cost // {})) as $cost
                | ($cost.text // $cost) as $t
                | ($t.input // {}) as $in
                | ($t.output // {}) as $out
                | ($in.cache // {}) as $cache
                | (if ($in | type) == "number" then $in else ($in.price // 0) end) as $ip
                | (if ($out | type) == "number" then $out else ($out.price // 0) end) as $op
                | {
                    i: $ip,
                    cr: (if ($cache.read | type) == "number" then $cache.read
                         elif ($cache.read | type) == "object" then $cache.read.price
                         else $ip end),
                    cw: (if ($cache.write | type) == "object" then ($cache.write | to_entries[0].value)
                         elif $cache.write != null then $cache.write
                         else $ip end),
                    o: $op,
                    r: (if ($out.reasoning | type) == "number" then $out.reasoning
                        elif ($out.reasoning | type) == "object" then $out.reasoning.price
                        else $op end)
                  }
             end) as $prices
          | .[$key] = $prices
        end)
' 2>/dev/null)
[ -n "$prices_json" ] || prices_json='{}'
# The sqlite3 CLI exposes bind parameters through .param, not argv.
prices_param=$(printf '%s' "$prices_json" | sed "s/'/''/g")

row=$(sqlite3 -readonly -cmd '.timeout 2000' -cmd ".param set ?1 '$prices_param'" "$db" "
WITH w AS (
    SELECT
        CAST(strftime('%s', 'now', 'localtime', 'start of day') AS INTEGER) * 1000 AS today,
        CAST(strftime('%s', 'now', 'localtime', '-6 days', 'start of day') AS INTEGER) * 1000 AS week,
        CAST(strftime('%s', 'now', 'localtime', 'start of month') AS INTEGER) * 1000 AS month
),
m AS (
    SELECT
        time_created,
        session_id,
        coalesce(json_extract(data, '\$.cost'), 0) AS cost_raw,
        coalesce(json_extract(data, '\$.tokens.input'), 0) AS tin,
        coalesce(json_extract(data, '\$.tokens.output'), 0) AS tout,
        coalesce(json_extract(data, '\$.tokens.reasoning'), 0) AS tre,
        coalesce(json_extract(data, '\$.tokens.cache.read'), 0) AS tcr,
        coalesce(json_extract(data, '\$.tokens.cache.write'), 0) AS tcw,
        coalesce($provider_expr, 'local') || '::' || coalesce($model_expr, '') AS pkey
    FROM $msg_table
    WHERE $role_filter
),
pr AS (
    SELECT key, value FROM json_each(?1)
),
pe AS (
    SELECT
        m.*,
        coalesce((
            m.tin * coalesce(json_extract(pr.value, '$.i'), 0)
            + m.tcr * coalesce(json_extract(pr.value, '$.cr'), 0)
            + m.tcw * coalesce(json_extract(pr.value, '$.cw'), 0)
            + m.tout * coalesce(json_extract(pr.value, '$.o'), 0)
            + m.tre * coalesce(json_extract(pr.value, '$.r'), 0)
        ) / 1000000.0, 0) AS est_cost
    FROM m LEFT JOIN pr ON pr.key = m.pkey
),
mc AS (
    SELECT
        time_created,
        session_id,
        tin, tout, tre, tcr, tcw,
        CASE WHEN cost_raw > 0 THEN cost_raw ELSE est_cost END AS cost,
        CASE WHEN cost_raw = 0 AND est_cost > 0 THEN 1 ELSE 0 END AS est
    FROM pe
)
SELECT
    coalesce(round(sum(CASE WHEN mc.time_created >= w.today THEN mc.cost END), 4), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.today THEN mc.tin END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.today THEN mc.tout END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.today THEN mc.tre END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.today THEN mc.tcr END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.today THEN mc.tcw END), 0),
    count(DISTINCT CASE WHEN mc.time_created >= w.today THEN mc.session_id END),
    coalesce(round(sum(CASE WHEN mc.time_created >= w.week THEN mc.cost END), 4), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.week THEN mc.tin END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.week THEN mc.tout END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.week THEN mc.tre END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.week THEN mc.tcr END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.week THEN mc.tcw END), 0),
    count(DISTINCT CASE WHEN mc.time_created >= w.week THEN mc.session_id END),
    coalesce(round(sum(CASE WHEN mc.time_created >= w.month THEN mc.cost END), 4), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.month THEN mc.tin END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.month THEN mc.tout END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.month THEN mc.tre END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.month THEN mc.tcr END), 0),
    coalesce(sum(CASE WHEN mc.time_created >= w.month THEN mc.tcw END), 0),
    count(DISTINCT CASE WHEN mc.time_created >= w.month THEN mc.session_id END),
    coalesce(round(sum(mc.cost), 4), 0),
    coalesce(sum(mc.tin), 0),
    coalesce(sum(mc.tout), 0),
    coalesce(sum(mc.tre), 0),
    coalesce(sum(mc.tcr), 0),
    coalesce(sum(mc.tcw), 0),
    coalesce(max(mc.est), 0)
FROM mc, w
" 2>/dev/null)

[ -n "$row" ] || fail db_error "Could not read the OpenCode database."

old_ifs=$IFS
IFS='|'
# shellcheck disable=SC2086
set -- $row
IFS=$old_ifs

t_cost=$(num "${1:-}")   t_in=$(num "${2:-}")   t_out=$(num "${3:-}")   t_re=$(num "${4:-}")   t_cr=$(num "${5:-}")   t_cw=$(num "${6:-}")   t_n=$(num "${7:-}")
w_cost=$(num "${8:-}")   w_in=$(num "${9:-}")   w_out=$(num "${10:-}")  w_re=$(num "${11:-}")  w_cr=$(num "${12:-}")  w_cw=$(num "${13:-}")  w_n=$(num "${14:-}")
m_cost=$(num "${15:-}")  m_in=$(num "${16:-}")  m_out=$(num "${17:-}")  m_re=$(num "${18:-}")  m_cr=$(num "${19:-}")  m_cw=$(num "${20:-}")  m_n=$(num "${21:-}")
a_cost=$(num "${22:-}")  a_in=$(num "${23:-}")  a_out=$(num "${24:-}")  a_re=$(num "${25:-}")  a_cr=$(num "${26:-}")  a_cw=$(num "${27:-}")
est_cost=$(num "${28:-}")

# Recent seven-day usage for the chart and provider summary.
daily_json=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" "
WITH RECURSIVE days(day) AS (
    SELECT date('now', 'localtime', '-6 days')
    UNION ALL
    SELECT date(day, '+1 day') FROM days WHERE day < date('now', 'localtime')
),
usage AS (
    SELECT
        date(time_created / 1000, 'unixepoch', 'localtime') AS day,
        coalesce(sum(
            coalesce(json_extract(data, '\$.tokens.input'), 0) +
            coalesce(json_extract(data, '\$.tokens.output'), 0) +
            coalesce(json_extract(data, '\$.tokens.reasoning'), 0) +
            coalesce(json_extract(data, '\$.tokens.cache.read'), 0) +
            coalesce(json_extract(data, '\$.tokens.cache.write'), 0)
        ), 0) AS tokens
    FROM $msg_table
    WHERE $role_filter
      AND time_created >= CAST(strftime('%s', 'now', 'localtime', '-6 days', 'start of day') AS INTEGER) * 1000
    GROUP BY day
)
SELECT coalesce(json_group_array(json_object(
    'date', days.day,
    'label', CASE strftime('%w', days.day)
        WHEN '0' THEN 'Sun' WHEN '1' THEN 'Mon' WHEN '2' THEN 'Tue'
        WHEN '3' THEN 'Wed' WHEN '4' THEN 'Thu' WHEN '5' THEN 'Fri'
        ELSE 'Sat' END,
    'tokens', coalesce(usage.tokens, 0)
)), '[]')
FROM days LEFT JOIN usage ON usage.day = days.day
" 2>/dev/null)
[ -n "$daily_json" ] || daily_json='[]'

providers_json=$(sqlite3 -readonly -cmd '.timeout 2000' -cmd ".param set ?1 '$prices_param'" "$db" "
WITH w AS (
    SELECT
        CAST(strftime('%s', 'now', 'localtime', '-6 days', 'start of day') AS INTEGER) * 1000 AS since,
        CAST(strftime('%s', 'now', 'localtime', 'start of month') AS INTEGER) * 1000 AS month_since
),
pr AS (
    SELECT key, value FROM json_each(?1)
),
m AS (
    SELECT
        coalesce($provider_expr, 'local') AS name,
        $model_expr AS model,
        time_created,
        coalesce(json_extract(data, '\$.cost'), 0) AS cost_raw,
        coalesce(json_extract(data, '\$.tokens.input'), 0) AS tin,
        coalesce(json_extract(data, '\$.tokens.output'), 0) AS tout,
        coalesce(json_extract(data, '\$.tokens.reasoning'), 0) AS tre,
        coalesce(json_extract(data, '\$.tokens.cache.read'), 0) AS tcr,
        coalesce(json_extract(data, '\$.tokens.cache.write'), 0) AS tcw,
        coalesce($provider_expr, 'local') || '::' || coalesce($model_expr, '') AS pkey
    FROM $msg_table, w
    WHERE $role_filter AND time_created >= (SELECT min(since, month_since) FROM w)
),
pe AS (
    SELECT
        m.*,
        coalesce((
            m.tin * coalesce(json_extract(pr.value, '\$.i'), 0)
            + m.tcr * coalesce(json_extract(pr.value, '\$.cr'), 0)
            + m.tcw * coalesce(json_extract(pr.value, '\$.cw'), 0)
            + m.tout * coalesce(json_extract(pr.value, '\$.o'), 0)
            + m.tre * coalesce(json_extract(pr.value, '\$.r'), 0)
        ) / 1000000.0, 0) AS est_cost
    FROM m LEFT JOIN pr ON pr.key = m.pkey
),
mc AS (
    SELECT
        name, model, time_created,
        tin + tout + tre + tcr + tcw AS tokens,
        CASE WHEN cost_raw > 0 THEN cost_raw ELSE est_cost END AS cost
    FROM pe
),
weekly AS (
    SELECT
        name,
        sum(CASE WHEN time_created >= (SELECT since FROM w) THEN tokens ELSE 0 END) AS tokens,
        sum(CASE WHEN time_created >= (SELECT month_since FROM w) THEN tokens ELSE 0 END) AS tokens_month,
        round(sum(CASE WHEN time_created >= (SELECT since FROM w) THEN cost ELSE 0 END), 4) AS cost,
        count(DISTINCT CASE WHEN time_created >= (SELECT since FROM w) THEN model END) AS models
    FROM mc
    GROUP BY name
    HAVING sum(CASE WHEN time_created >= (SELECT since FROM w) THEN 1 ELSE 0 END) > 0
)
SELECT coalesce(json_group_array(json_object(
    'name', name, 'tokens', tokens, 'tokens_month', tokens_month,
    'cost', cost, 'models', models
)), '[]') FROM weekly
" 2>/dev/null)
[ -n "$providers_json" ] || providers_json='[]'

models_count=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" "
SELECT count(DISTINCT $model_expr)
FROM $msg_table
WHERE $role_filter
  AND time_created >= CAST(strftime('%s', 'now', 'localtime', '-6 days', 'start of day') AS INTEGER) * 1000
" 2>/dev/null)
models_count=$(num "$models_count")

# OpenCode Go subscription limits, from the API using the local auth.json key.
limits_json=$(fetch_go_limits)
[ -n "$limits_json" ] || limits_json='{"available":false,"reason":"error"}'

# The API reports the end of the current 5-hour bucket in resetsAt, so the local
# count has to follow that bucket instead of a plain window from now: the bucket
# can end in the future, and then "now minus 5h" includes usage the API ignores.
window_start=$(printf '%s' "$limits_json" | jq -r '
    (.rolling.resetsAt // empty) as $r
    | ($r | sub("\\.[0-9]+Z$"; "Z") | fromdate?) as $end
    | if $end == null then empty else $end - 18000 end
' 2>/dev/null)
case "$window_start" in
    ''|*[!0-9]*) window_start=$((now - 18000)) ;;
esac
# Keep the window inside the last five hours even if the API reports a stale or
# future resetsAt, which happens right after a bucket rolls over.
if [ "$window_start" -gt "$now" ]; then
    window_start=$now
fi
if [ "$window_start" -lt $((now - 18000)) ]; then
    window_start=$((now - 18000))
fi
window_start_ms=$((window_start * 1000))

# Local OpenCode Go tokens in the same 5-hour bucket as the quota API.
tokens_5h=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" "
SELECT coalesce(sum(
    coalesce(json_extract(data, '\$.tokens.input'), 0) +
    coalesce(json_extract(data, '\$.tokens.output'), 0) +
    coalesce(json_extract(data, '\$.tokens.reasoning'), 0) +
    coalesce(json_extract(data, '\$.tokens.cache.read'), 0) +
    coalesce(json_extract(data, '\$.tokens.cache.write'), 0)
), 0)
FROM $msg_table
WHERE $role_filter
  AND $provider_expr = 'opencode-go'
  AND time_created >= $window_start_ms
" 2>/dev/null)
tokens_5h=$(num "$tokens_5h")

# Assistant replies in the same bucket. The Go 5-hour allowance is measured in
# requests, not tokens, so this is the number that drives the API percentage.
requests_5h=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" "
SELECT count(*)
FROM $msg_table
WHERE $role_filter
  AND $provider_expr = 'opencode-go'
  AND time_created >= $window_start_ms
" 2>/dev/null)
requests_5h=$(num "$requests_5h")

jq -cn --argjson now "$now" \
    --argjson tc "$t_cost" --argjson ti "$t_in" --argjson to "$t_out" --argjson tr "$t_re" --argjson tcr "$t_cr" --argjson tcw "$t_cw" --argjson tn "$t_n" \
    --argjson wc "$w_cost" --argjson wi "$w_in" --argjson wo "$w_out" --argjson wr "$w_re" --argjson wcr "$w_cr" --argjson wcw "$w_cw" --argjson wn "$w_n" \
    --argjson mc "$m_cost" --argjson mi "$m_in" --argjson mo "$m_out" --argjson mr "$m_re" --argjson mcr "$m_cr" --argjson mcw "$m_cw" --argjson mn "$m_n" \
    --argjson ai "$a_in" --argjson ao "$a_out" --argjson ar "$a_re" --argjson acr "$a_cr" --argjson acw "$a_cw" \
    --argjson daily "$daily_json" --argjson providers "$providers_json" --argjson models "$models_count" \
    --argjson tokens5h "$tokens_5h" \
    --argjson req5h "$requests_5h" \
    --argjson est "$est_cost" \
    --argjson limits "$limits_json" \
    '{
        status: "ok",
        captured_at: $now,
        tokens_all_time: ($ai + $ao + $ar + $acr + $acw),
        recent_usage: $daily,
        providers: $providers,
        models: $models,
        tokens_last_5h: $tokens5h,
        requests_last_5h: $req5h,
        cost_estimated: ($est == 1),
        limits: $limits,
        windows: {
            today: {
                cost: $tc,
                tokens_input: $ti, tokens_output: $to, tokens_reasoning: $tr,
                tokens_cache_read: $tcr, tokens_cache_write: $tcw,
                tokens_total: ($ti + $to + $tr + $tcr + $tcw),
                sessions: $tn
            },
            week: {
                cost: $wc,
                tokens_input: $wi, tokens_output: $wo, tokens_reasoning: $wr,
                tokens_cache_read: $wcr, tokens_cache_write: $wcw,
                tokens_total: ($wi + $wo + $wr + $wcr + $wcw),
                sessions: $wn
            },
            month: {
                cost: $mc,
                tokens_input: $mi, tokens_output: $mo, tokens_reasoning: $mr,
                tokens_cache_read: $mcr, tokens_cache_write: $mcw,
                tokens_total: ($mi + $mo + $mr + $mcr + $mcw),
                sessions: $mn
            }
        }
    }'
