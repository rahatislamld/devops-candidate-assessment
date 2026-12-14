#!/usr/bin/env bash
# Server health check. Exit codes: 0 healthy, 1 warning, 2 critical, 3 script or usage error.
set -euo pipefail
export LC_ALL=C

cpu_warn=90 cpu_crit=98
mem_warn=85 mem_crit=95
disk_warn=80 disk_crit=90
load_warn=1.5 load_crit=3.0
log_file=health_log.txt
max_size=1048576
keep=5
json=false

usage() {
  cat <<'USAGE'
Usage: system_health.sh [options]

  --cpu N          CPU warning threshold in percent (default 90)
  --mem N          memory warning threshold in percent (default 85)
  --disk N         disk warning threshold in percent (default 80)
  --load N         1-minute load per CPU warning threshold (default 1.5)
  --cpu-crit N     CPU critical threshold (default 98)
  --mem-crit N     memory critical threshold (default 95)
  --disk-crit N    disk critical threshold (default 90)
  --load-crit N    load per CPU critical threshold (default 3.0)
  --json           write the entry as one line of JSON
  --log FILE       log file (default ./health_log.txt)
  --max-size B     rotate when the log reaches B bytes (default 1048576)
  --keep N         number of rotated logs to keep (default 5)
  --help           show this help

A warning threshold above its critical threshold raises the critical one to match.
Exit codes: 0 healthy, 1 warning, 2 critical, 3 script or usage error.
USAGE
}

die() {
  echo "system_health.sh: $*" >&2
  exit 3
}
trap 'echo "system_health.sh: failed at line $LINENO" >&2; exit 3' ERR

while (($#)); do
  case $1 in
    --help) usage; exit 0 ;;
    --json) json=true; shift; continue ;;
    --cpu | --mem | --disk | --load | --cpu-crit | --mem-crit | --disk-crit | --load-crit | --log | --max-size | --keep)
      (($# >= 2)) || die "$1 needs a value"
      ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  case $1 in
    --log) log_file=$2 ;;
    --load | --load-crit)
      [[ $2 =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "$1 needs a number"
      if [[ $1 == --load ]]; then load_warn=$2; else load_crit=$2; fi
      ;;
    *)
      [[ $2 =~ ^(0|[1-9][0-9]{0,11})$ ]] || die "$1 needs a whole number"
      case $1 in
        --cpu) cpu_warn=$2 ;;
        --mem) mem_warn=$2 ;;
        --disk) disk_warn=$2 ;;
        --cpu-crit) cpu_crit=$2 ;;
        --mem-crit) mem_crit=$2 ;;
        --disk-crit) disk_crit=$2 ;;
        --max-size) max_size=$2 ;;
        --keep) keep=$2 ;;
      esac
      ;;
  esac
  shift 2
done

((cpu_warn <= 100 && mem_warn <= 100 && disk_warn <= 100)) || die "percent thresholds must be 0 to 100"
((max_size > 0 && keep > 0)) || die "--max-size and --keep must be above 0"
((cpu_crit >= cpu_warn)) || cpu_crit=$cpu_warn
((mem_crit >= mem_warn)) || mem_crit=$mem_warn
((disk_crit >= disk_warn)) || disk_crit=$disk_warn

status=0
warnings=()

# greater A B: true when A > B (decimals allowed)
greater() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }

# check NAME VALUE WARN CRIT
check() {
  local level limit
  if greater "$2" "$4"; then
    level=critical limit=$4
    status=2
  elif greater "$2" "$3"; then
    level=warning limit=$3
    ((status > 0)) || status=1
  else
    return 0
  fi
  warnings+=("$1 is $2, above the $level limit of $limit")
}

json_string() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//[[:cntrl:]]/ }
  printf '"%s"' "$s"
}

cpu_times() { awk '/^cpu / { idle = $5 + $6; for (i = 2; i <= 9; i++) total += $i; print total, idle }' /proc/stat; }

read -r total1 idle1 <<<"$(cpu_times)"
sleep 1
read -r total2 idle2 <<<"$(cpu_times)"
cpu=$(awk -v t=$((total2 - total1)) -v i=$((idle2 - idle1)) 'BEGIN { p = t > 0 ? 100 * (t - i) / t : 0; printf "%.1f", p < 0 ? 0 : p }')

mem=$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { printf "%.1f", 100 * (t - a) / t }' /proc/meminfo)

read -r load1 load5 load15 _ </proc/loadavg
cores=$(nproc)
load_per_cpu=$(awk -v l="$load1" -v c="$cores" 'BEGIN { printf "%.2f", l / c }')

check "CPU percent" "$cpu" "$cpu_warn" "$cpu_crit"
check "memory percent" "$mem" "$mem_warn" "$mem_crit"
check "load per CPU" "$load_per_cpu" "$load_warn" "$load_crit"

# Local filesystems only, so a hung network share cannot block the check.
# df may return non-zero for a mount it cannot read; the others are still listed.
df_output=$(df -PTl -x tmpfs -x devtmpfs -x squashfs -x efivarfs 2>/dev/null || true)
disk_text=() disk_json=()
while read -r _ type _ _ _ percent mount; do
  [[ $percent == *% ]] || continue
  [[ $type == overlay && $mount != / ]] && continue
  percent=${percent%\%}
  disk_text+=("  $mount: ${percent}%")
  disk_json+=("{\"mount\":$(json_string "$mount"),\"percent\":$percent}")
  check "disk percent on $mount" "$percent" "$disk_warn" "$disk_crit"
done <<<"$df_output"
((${#disk_text[@]})) || die "could not read any filesystem"

proc_text=() proc_json=()
ps_output=$(ps -eo pid=,user=,pmem=,rss=,comm= --sort=-rss | awk 'NR <= 5')
while read -r pid user pmem rss command; do
  proc_text+=("  $pid $user ${pmem}% ${rss}KB $command")
  proc_json+=("{\"pid\":$pid,\"user\":$(json_string "$user"),\"mem_percent\":$pmem,\"rss_kb\":$rss,\"command\":$(json_string "$command")}")
done <<<"$ps_output"

names=(healthy warning critical)
timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
host=$(uname -n)

join() {
  local IFS=,
  echo "$*"
}

if $json; then
  warning_json=()
  for w in "${warnings[@]+"${warnings[@]}"}"; do
    warning_json+=("$(json_string "$w")")
  done
  entry="{\"timestamp\":\"$timestamp\",\"host\":$(json_string "$host"),\"status\":\"${names[status]}\",\"cpu_percent\":$cpu,\"mem_percent\":$mem"
  entry+=",\"load\":[$load1,$load5,$load15],\"cpus\":$cores,\"disks\":[$(join "${disk_json[@]}")]"
  entry+=",\"top_processes\":[$(join "${proc_json[@]+"${proc_json[@]}"}")],\"warnings\":[$(join "${warning_json[@]+"${warning_json[@]}"}")]}"
else
  entry="[$timestamp] host=$host status=${names[status]}
CPU: ${cpu}%  Memory: ${mem}%  Load: $load1 $load5 $load15 ($cores CPUs)
Disks:
$(printf '%s\n' "${disk_text[@]}")
Top 5 processes by memory (pid user mem rss command):
$(printf '%s\n' "${proc_text[@]+"${proc_text[@]}"}")"
fi

# Warnings go to stderr so that --json output stays valid JSON
for w in "${warnings[@]+"${warnings[@]}"}"; do
  echo "[WARNING] $w" >&2
done

mkdir -p "$(dirname "$log_file")"
exec 9>>"$log_file.lock"
flock -w 30 9 || die "another run holds the log lock"

if [[ -f $log_file ]] && (($(stat -c %s "$log_file") >= max_size)); then
  for ((i = keep - 1; i >= 1; i--)); do
    if [[ -f $log_file.$i ]]; then mv -f "$log_file.$i" "$log_file.$((i + 1))"; fi
  done
  mv -f "$log_file" "$log_file.1"
fi

printf '%s\n' "$entry" >>"$log_file"
if ! $json; then
  for w in "${warnings[@]+"${warnings[@]}"}"; do
    printf '[WARNING] %s\n' "$w" >>"$log_file"
  done
fi
printf '%s\n' "$entry"

exit "$status"
