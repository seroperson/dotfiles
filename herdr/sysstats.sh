#!/usr/bin/env bash
# One-shot cpu/mem + provider billing-phase line for the tab-bar status area:
# herdr's [ui] tab_bar_right command entry runs this on its own
# interval_seconds, so no daemon is needed
# Nerd Font glyphs only - herdr strips ANSI control chars from command output
# (src/app/tab_bar_status.rs sanitize_status_text) and the entry config has no
# color fields, so thresholds are shown by swapping the icon shape instead
# cpu is the delta since the previous run, kept in a state file
set -u

# The same tick sweeps agent labels: the hook re-reports only panes whose
# sidebar label no longer matches what it computes (claude/hooks/herdr-tab-name.sh --auto),
# which is how a /rename lands without pressing prefix+u. HERDR_BIN_PATH keeps
# herdr reachable when the server was started with a bare PATH
if [ -n "${HERDR_BIN_PATH:-}" ]; then
  PATH="$PATH:$(dirname "$HERDR_BIN_PATH")"
  export PATH
fi
sh "$HOME/.claude/hooks/herdr-tab-name.sh" --auto >/dev/null 2>&1 || true

# The same tick publishes the z.ai plan windows to omp, pi and opencode panes as the
# sidebar's $zai_limit (usagebar has no zai route; herdr/zai-quota.sh). It
# throttles itself to a minute, so the 5s tick costs one stat call
sh "$HOME/.config/herdr/zai-quota.sh" >/dev/null 2>&1 || true

state="${XDG_RUNTIME_DIR:-/tmp}/herdr-sysstats.state"

read -r busy idle < <(awk '/^cpu /{print $2+$3+$4+$7+$8+$9, $5+$6; exit}' /proc/stat)
total=$((busy + idle))

prev_busy=0
prev_total=0
[[ -r $state ]] && read -r prev_busy prev_total < "$state"
printf '%s %s\n' "$busy" "$total" > "$state"

if (( total > prev_total )); then
  cpu=$((100 * (busy - prev_busy) / (total - prev_total)))
else
  cpu=0
fi
mem=$(awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf "%d", 100*(t-a)/t}' /proc/meminfo)

# icon picks the warn glyph at >=70 and the alert glyph at >=90
icon() {
  local v=$1 normal=$2 warn=$3 alert=$4
  if (( v >= 90 )); then printf '%s' "$alert"
  elif (( v >= 70 )); then printf '%s' "$warn"
  else printf '%s' "$normal"
  fi
}

# normal / warn (>=70) / alert (>=90) glyphs per metric, shape carries the
# state because color is unavailable here (see header)
cpu_i=$(icon "$cpu" '' '' '')
mem_i=$(icon "$mem" '' '' '')

# Peak billing windows in UTC hours, [start, end), weekdays only - this used to
# live per agent in claude/statusline.py; herdr shows it once for every pane.
# DeepSeek bills 2x in 01:00-04:00 and 06:00-10:00
# (api-docs.deepseek.com/quick_start/pricing), z.ai deducts full points only
# in 14:00-18:00 UTC+8 = 06:00-10:00 UTC and half points everywhere else,
# weekends included (docs.z.ai/devpack/overview)
ds_peak() {
  local h=$1 d=$2
  (( d >= 1 && d <= 5 && (h >= 1 && h < 4 || h >= 6 && h < 10) ))
}
glm_peak() {
  local h=$1 d=$2
  (( d >= 1 && d <= 5 && h >= 6 && h < 10 ))
}

now=$(date -u +%s)
hour=$(( now / 3600 % 24 ))
# epoch day 0 (1970-01-01) was a Thursday = 4 on date(1)'s Sunday-0 scale
wday=$(( (now / 86400 + 4) % 7 ))

# minutes until the schedule flips phase - boundaries fall on the hour, so
# whole hours are walked forward, at most Friday 10:00 -> Monday 01:00 (63
# steps) when both vendors sit out the weekend
until_flip() {
  local peak=$1 in_now in_t t h d
  if "$peak" "$hour" "$wday"; then in_now=1; else in_now=0; fi
  t=$(( (now / 3600 + 1) * 3600 ))
  while :; do
    h=$(( t / 3600 % 24 ))
    d=$(( (t / 86400 + 4) % 7 ))
    if "$peak" "$h" "$d"; then in_t=1; else in_t=0; fi
    (( in_t != in_now )) && break
    t=$(( t + 3600 ))
  done
  echo $(( (t - now) / 60 ))
}

fmt_minutes() {
  local m=$1
  if (( m >= 1440 )); then printf '%dd%02dh' $(( m / 1440 )) $(( m % 1440 / 60 ))
  elif (( m >= 60 )); then printf '%dh%02dm' $(( m / 60 )) $(( m % 60 ))
  else printf '%dm' "$m"
  fi
}

# bolt = peak rates, moon = off-peak; spelled out as escapes so the glyphs
# survive editor/transport mangling (same rule as pi/extensions/zai-usage.ts)
PEAK_GLYPH=$'\uf0e7'
OFF_GLYPH=$'\uf186'

phase_segment() {
  local label=$1 peak=$2 glyph
  if "$peak" "$hour" "$wday"; then glyph=$PEAK_GLYPH; else glyph=$OFF_GLYPH; fi
  printf '%s %s%s' "$label" "$glyph" "$(fmt_minutes "$(until_flip "$peak")")"
}

printf '%s  %s' "$(phase_segment DS ds_peak)" "$(phase_segment GLM glm_peak)"
