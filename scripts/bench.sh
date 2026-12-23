#!/bin/bash
secs=$1; shift
VIEW_STATS=1 GVIEW_STATS=1 "$@" &
pid=$!
read -p "Press Space in the viewer, then Enter here "
t0=$(awk '{print $14+$15}' /proc/$pid/stat)
sleep $secs
t1=$(awk '{print $14+$15}' /proc/$pid/stat)
echo "cpu: $(( (t1-t0)*100/($(getconf CLK_TCK)*secs) ))% of one core"
kill $pid
