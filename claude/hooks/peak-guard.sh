#!/usr/bin/env bash
# peak-guard.sh <provider> [base-url] prints why a run must stop during its vendor's peak, nothing otherwise
# PEAK_GUARD_NOW fakes the clock in epoch seconds
# Self-check: bash peak-guard.sh --test

# UTC hours [start, end) on weekdays, d on date(1)'s Sunday-0 scale
# api-docs.deepseek.com/quick_start/pricing: 2x price, Chinese public holidays stay off-peak but are not modeled
ds_peak() {
  local h=$1 d=$2
  (( d >= 1 && d <= 5 && (h >= 1 && h < 4 || h >= 6 && h < 10) ))
}
# docs.z.ai/devpack/overview: full credits in 14:00-18:00 UTC+8, half at every other hour and all weekend
glm_peak() {
  local h=$1 d=$2
  (( d >= 1 && d <= 5 && h >= 6 && h < 10 ))
}

# epoch day 0 (1970-01-01) was a Thursday = 4 on date(1)'s Sunday-0 scale
peak_at() {
  local peak=$1 t=$2
  "$peak" $(( t / 3600 % 24 )) $(( (t / 86400 + 4) % 7 ))
}

# boundaries fall on the hour, so whole hours are walked, at most 63 from Friday 10:00 to Monday 01:00
until_flip() {
  local peak=$1 now=$2 in_now in_t t
  if peak_at "$peak" "$now"; then in_now=1; else in_now=0; fi
  t=$(( (now / 3600 + 1) * 3600 ))
  while :; do
    if peak_at "$peak" "$t"; then in_t=1; else in_t=0; fi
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

# the billing vendor decides, not the model name: GLM through OpenCode Go, anything through Zen or OpenRouter bills flat
peak_schedule() {
  local provider=${1,,} url=${2,,} model=${3,,}
  case $provider in
    deepseek) echo ds_peak; return ;;
    zai | zai-* | zhipuai*) echo glm_peak; return ;;
    # opencode.ai/inference/go/v1/models lists the 2x multiplier for both DeepSeek models only
    opencode-go) [[ $model == deepseek* ]] && echo ds_peak; return ;;
  esac
  case $url in
    *://api.deepseek.com*) echo ds_peak ;;
    *://api.z.ai* | *://open.bigmodel.cn*) echo glm_peak ;;
  esac
}

decide() {
  local now=${PEAK_GUARD_NOW:-$(date +%s)} peak vendor charge
  peak=$(peak_schedule "${1:-}" "${2:-}" "${3:-}")
  [[ -n $peak ]] && peak_at "$peak" "$now" || return 0
  if [[ $peak == ds_peak ]]; then vendor=DeepSeek charge=price; else vendor=z.ai charge=credits; fi
  [[ ${1,,} == opencode-go ]] && charge=allowance
  printf 'Stopped: %s peak hours bill 2x %s for another %s. Wait for off-peak, or switch to a model from another provider\n' \
    "$vendor" "$charge" "$(fmt_minutes "$(until_flip "$peak" "$now")")"
}

[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

if [[ ${1:-} == --test ]]; then
  fail=0
  check() { # name, epoch, provider, base-url, expected output substring or "" for silence, model
    local out
    out=$(PEAK_GUARD_NOW=$2 decide "$3" "$4" "${6:-}")
    if [[ -z $5 && -z $out ]] || [[ -n $5 && $out == *"$5"* ]]; then
      echo "  ok   $1"
    else
      echo "  FAIL $1 (expected '${5:-silence}', got '$out')"
      fail=1
    fi
  }
  wed_0730=$(date -u -d '2026-11-11 07:30' +%s)
  wed_0515=$(date -u -d '2026-11-11 05:15' +%s)
  wed_0200=$(date -u -d '2026-11-11 02:00' +%s)
  fri_0930=$(date -u -d '2026-11-13 09:30' +%s)
  sat_0700=$(date -u -d '2026-11-14 07:00' +%s)
  check "z.ai coding plan at peak"        "$wed_0730" zai-coding-plan "" "z.ai peak hours bill 2x credits for another 2h30m"
  check "pi's zai provider at peak"       "$wed_0730" zai "" "z.ai peak"
  check "deepseek second window"          "$wed_0730" deepseek "" "DeepSeek peak hours bill 2x price for another 2h30m"
  check "deepseek first window only"      "$wed_0200" deepseek "" "for another 2h00m"
  check "z.ai off-peak at 02:00"          "$wed_0200" zai-coding-plan "" ""
  check "between deepseek windows"        "$wed_0515" deepseek "" ""
  check "friday peak counts to its end"   "$fri_0930" zai "" "for another 30m"
  check "saturday is off-peak"            "$sat_0700" zai "" ""
  check "glm through opencode go"         "$wed_0730" opencode-go "https://opencode.ai/zen/go/v1" ""
  check "deepseek through opencode go"    "$wed_0730" opencode-go "https://opencode.ai/inference/go/openai/v1" "DeepSeek peak hours bill 2x allowance for another 2h30m" deepseek-v4.1-flash
  check "glm on go by model name"         "$wed_0730" opencode-go "https://opencode.ai/inference/go/openai/v1" "" glm-5.3-flash
  check "deepseek on go between windows"  "$wed_0515" opencode-go "https://opencode.ai/inference/go/openai/v1" "" deepseek-v4.1-flash
  check "custom provider on deepseek api" "$wed_0730" my-ds "https://api.deepseek.com/anthropic" "DeepSeek peak"
  check "custom provider on z.ai api"     "$wed_0730" glm "https://api.z.ai/api/coding/paas/v4" "z.ai peak"
  check "no provider at all"              "$wed_0730" "" "" ""
  exit $fail
fi

decide "$@"
