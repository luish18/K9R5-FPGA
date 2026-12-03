#!/bin/sh
# K9R5 Linux in simulation: init of the busybox and rvv variants
# (rdinit=/k9r5-init.sh). Runs a fixed sequence of checks without a login, then prints
# the marker the testbench waits for (K9R5_LINUX_PASS or K9R5_LINUX_FAIL).
# Every command costs minutes of wall-clock time in simulation: keep it short.

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null

echo "K9R5 userspace up"
uname -a
cat /proc/cpuinfo
free

status=0
# rvv variant: Ara's RVV apps, built for Linux into /k9r5/rvv
for app in /k9r5/rvv/*; do
    [ -x "$app" ] || continue
    echo "K9R5 running $app"
    if "$app"; then
        echo "K9R5 $app passed"
    else
        echo "K9R5 $app failed with $?"
        status=1
    fi
done

if [ "$status" -eq 0 ]; then
    echo "K9R5_LINUX_PASS"
else
    echo "K9R5_LINUX_FAIL"
fi

# As PID 1 this script must never exit
while :; do sleep 3600; done
