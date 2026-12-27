#!/usr/bin/env bash
# Sends bytes to the nRF52 over Bluetooth and shows what comes back.
#   ./ble_send.sh 68 65 6c 6c 6f     (hex bytes)
#   ./ble_send.sh                    (the OTA ABORT packet)
ADDR=${ADDR:-E7:5C:1C:1C:6E:70}
RX=6e400002-b5a3-f393-e0a9-e50e24dcca9e
TX=6e400003-b5a3-f393-e0a9-e50e24dcca9e

[ $# -eq 0 ] && set -- a5 5a 13 01 00 00 8b 33
bytes=
for b in "$@"; do bytes+="0x${b#0x} "; done

fail() { echo "$1"; exit 1; }
say() { echo "$1" >&"${BT[1]}"; }

# wait_for SECONDS REGEX: reads until a line matches, and leaves it in $line
wait_for() {
    local end=$((${EPOCHREALTIME/[.,]/} + $1 * 1000000))
    while ((${EPOCHREALTIME/[.,]/} < end)); do
        IFS= read -r -t 0.2 -u "${BT[0]}" line || continue
        [[ $line =~ $2 ]] && return 0
    done
    return 1
}

# the PC has to have seen the board at least once
if ! bluetoothctl info "$ADDR" | grep -q Name; then
    bluetoothctl --timeout 6 scan on > /dev/null
fi

coproc BT { exec stdbuf -oL bluetoothctl 2>&1; }
trap 'say quit 2> /dev/null' EXIT

wait_for 3 'Agent registered' || fail "bluetoothctl didn't start"

say "connect $ADDR"
wait_for 10 'Connection successful|Failed to connect|not available' ||
    fail "connecting took too long"
[[ $line == *successful* ]] || fail "$line"

say "menu gatt"
for try in {1..20}; do
    say "select-attribute $TX"
    say "acquire-notify"
    wait_for 2 'AcquireNotify success|Failed to acquire|No attribute|No device' ||
        fail "couldn't listen for the answer"
    [[ $line == *No\ * ]] || break
    sleep 0.1 # the PC is still reading the board's services
done
[[ $line == *success* ]] || fail "$line"

say "select-attribute $RX"
say "write \"${bytes% }\""
wait_for 2 'Notification:|Failed to write' || fail "nothing came back"
[[ $line == *Notification* ]] || fail "$line"
while IFS= read -r -t 0.1 -u "${BT[0]}" line; do
    [[ $line =~ ([0-9a-f]{2}\ )+ ]] && echo "${line#*  }"
done
exit 0
