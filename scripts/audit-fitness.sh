#!/system/bin/sh
# One-shot audit of the fitness / physical-activity permission state.
#
#   adb push scripts/audit-fitness.sh /data/local/tmp/
#   adb shell sh /data/local/tmp/audit-fitness.sh
#
# Prints, per package: package-level AppOps value, whether the permission is
# declared in the manifest, and which fitness permissions are granted=true.
# Ends with a summary that makes it obvious whether anything is left to grant.

PERMS="android.permission.ACTIVITY_RECOGNITION android.permission.BODY_SENSORS android.permission.BODY_SENSORS_BACKGROUND"

TOT=0; ALLOW=0; DECL=0; HOLD=0; NODECL=0

echo "===== fitness permission audit ====="
echo "group: android.permission-group.ACTIVITY_RECOGNITION"
echo ""
printf "%-46s %-7s %-5s %s\n" "PACKAGE" "appops" "decl" "granted"

for line in $(pm list packages -U --user 0 | sed 's/^package://' | tr ' ' ':'); do
    p=${line%%:*}
    TOT=$((TOT + 1))

    pa=$(cmd appops get --user 0 "$p" ACTIVITY_RECOGNITION 2>/dev/null | awk '/^ACTIVITY_RECOGNITION:/{print $2}')
    [ "$pa" = "allow" ] && ALLOW=$((ALLOW + 1))

    d=$(dumpsys package "$p" 2>/dev/null)
    dec="no"; g=""
    for perm in $PERMS; do
        echo "$d" | grep -qE "^[[:space:]]+$perm(: granted=.*)?$" && { dec="yes"; DECL=$((DECL + 1)); }
        echo "$d" | grep -qE "^[[:space:]]+$perm: granted=true"  && { g="$g${perm##*.} "; HOLD=$((HOLD + 1)); }
    done
    [ "$dec" = "no" ] && NODECL=$((NODECL + 1))

    printf "%-46s %-7s %-5s %s\n" "$p" "${pa:-none}" "$dec" "${g:-none}"
done

echo ""
echo "===== summary ====="
echo "packages                          : $TOT"
echo "AppOps ACTIVITY_RECOGNITION=allow : $ALLOW/$TOT"
echo "declaring entries                 : $DECL"
echo "granted=true entries              : $HOLD"
echo "packages that cannot hold it      : $NODECL"
echo ""
echo "note: a package that does not declare the permission in its manifest can"
echo "      never hold it - pm grant is a silent no-op for it, and Settings"
echo "      shows no toggle. This is an Android rule, not a defect."
