#!/bin/sh
set -eu
dev=$(readlink -f /run/arch-storage/device)
test "$dev" = "$(findmnt -nro SOURCE /)"
base=/sys/class/block/${dev##*/}
id=$(cat /etc/arch-online-storage-id)
test -n "$id"
test "$(cat "$base/backend")" = "$id"
q=$base/queue
case "$(cat "$q/scheduler")" in
    *'[mq-deadline]'*) ;;
    *) exit 0 ;;
esac
set_queue() {
    if [ "$(cat "$q/$1")" != "$2" ]; then
        printf '%s\n' "$2" > "$q/$1"
    fi
}
set_queue nr_requests 8
set_queue iosched/async_depth 4
set_queue max_sectors_kb 1024

bdi=/sys/class/bdi/$(cat "$base/dev")
printf '%s\n' 67108864 >/proc/sys/vm/dirty_background_bytes
printf '%s\n' 402653184 >/proc/sys/vm/dirty_bytes
printf '%s\n' 0 > "$bdi/strict_limit"
printf '%s\n' 100 > "$bdi/max_ratio"
