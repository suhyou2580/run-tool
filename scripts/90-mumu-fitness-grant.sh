#!/system/bin/sh
# FitRelief permission watchdog.
#
# Install to /data/adb/service.d/90-mumu-fitness-grant.sh (KernelSU) or
# /data/adb/service.d/ in Magisk so it runs on every boot.
#
# For every Android user it does three things:
#   1. AppOps ACTIVITY_RECOGNITION = allow for every installed package
#   2. pm grant ACTIVITY_RECOGNITION / BODY_SENSORS(_BACKGROUND) for packages that
#      actually declare them, looping until granted=true
#   3. re-scan when the package set changes (checked every 60s) and re-assert the
#      whole thing every 10 minutes, so a manual revoke or a fresh install gets
#      picked up again without rebooting
#
# Logs:    /data/local/tmp/mumu_fitness_grant.log
# Targets: /data/local/tmp/mumu_fitness_targets.txt
# Lock:    /data/local/tmp/mumu_fitness_watchdog.pid

LOG=/data/local/tmp/mumu_fitness_grant.log
TARGETS=/data/local/tmp/mumu_fitness_targets.txt
LOCK=/data/local/tmp/mumu_fitness_watchdog.pid
PERMS="android.permission.ACTIVITY_RECOGNITION android.permission.BODY_SENSORS android.permission.BODY_SENSORS_BACKGROUND"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# does this package declare the permission in its manifest?
declared() { echo "$1" | grep -qE "^[[:space:]]+$2(: granted=.*)?$"; }
# is it already granted?
isgranted() { dumpsys package "$1" 2>/dev/null | grep -qE "^[[:space:]]+$2: granted=true"; }
# every user id on this device
userlist() { U=$(pm list users | awk -F'[{:]' '/UserInfo/{print $2}'); [ -z "$U" ] && U=0; echo $U; }

# single instance
if [ -f "$LOCK" ]; then
    OLD=$(cat "$LOCK" 2>/dev/null)
    if [ -n "$OLD" ] && [ "$OLD" != "$$" ] && kill -0 "$OLD" 2>/dev/null; then
        exit 0
    fi
fi
echo $$ > "$LOCK"

sweep() {
    for u in $(userlist); do
        pm list packages -U --user "$u" | sed 's/^package://' | while read -r line; do
            p=${line%% *}
            cmd appops set --user "$u" "$p" ACTIVITY_RECOGNITION allow >/dev/null 2>&1
            d=$(dumpsys package "$p" 2>/dev/null)
            for perm in $PERMS; do
                if declared "$d" "$perm"; then
                    echo "$u $p $perm" >> "$TARGETS"
                    if ! isgranted "$p" "$perm"; then
                        pm grant --user "$u" "$p" "$perm" >/dev/null 2>&1
                        if isgranted "$p" "$perm"; then
                            log "GRANTED user=$u $p $perm"
                        else
                            log "GRANT-FAILED user=$u $p $perm"
                        fi
                    fi
                fi
            done
        done
    done
    sort -u "$TARGETS" -o "$TARGETS" 2>/dev/null
}

# wait for the framework to be up
while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done
sleep 8

log "=== watchdog start (pid $$) users=$(userlist) ==="
: > "$TARGETS"
sweep
log "boot sweep done; packages=$(pm list packages | wc -l) targets=$(wc -l < "$TARGETS")"

LAST="$(pm list packages | cksum)"
N=0
while true; do
    sleep 60
    N=$((N + 1))
    CUR="$(pm list packages | cksum)"
    if [ "$CUR" != "$LAST" ]; then
        LAST="$CUR"
        sweep
        log "package set changed -> sweep; targets=$(wc -l < "$TARGETS")"
    fi
    if [ $((N % 10)) -eq 0 ]; then
        sweep
        log "periodic re-assert #$N; targets=$(wc -l < "$TARGETS")"
    fi
done
