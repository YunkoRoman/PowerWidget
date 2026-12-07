#!/bin/zsh
# Resource use of the running PowerWidget: disk, memory, CPU, wakeups per second and energy impact.
# Usage: Tools/measure.sh [seconds]   (default 30; a closed popover is the normal idle state)
SECS=${1:-30}
P=$(pgrep -x PowerWidget) || { echo "PowerWidget is not running"; exit 1; }
APP=~/Applications/PowerWidget.app
echo "disk:       $(du -sk $APP | awk '{print $1}') KB (binary $(stat -f %z $APP/Contents/MacOS/PowerWidget | awk '{printf "%d", $1/1024}') KB)"
echo "memory:     $(footprint $P 2>/dev/null | grep -m1 phys_footprint: | awk '{print $2, $3}')"
N=$(( SECS / 3 + 1 ))
top -pid $P -l $N -s 3 -stats cpu,idlew,power 2>/dev/null | grep -E '^[0-9]+\.[0-9]+' | tail -n +2 | awk '
  {c+=$1; w+=$2/3; p+=$3; n++} END {if (n) printf "cpu:        %.2f %% average\nwakeups:    %.1f per second\nenergy:     %.2f (top power score)\nsamples:    %d over ~%d s\n", c/n, w/n, p/n, n, n*3}'
