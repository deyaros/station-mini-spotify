#!/bin/sh
# One volume for everything: the Spotify slider and Alice's volume ("Алиса,
# громкость 3") both mean the speaker's Master control. AirPlay already drives
# Master directly (shairport mixer_control_name).
# Soloist's own volume doesn't change the sound here (apulse ignores it), so
# the slider only has to be forwarded to Master, and Master mirrored back.
#   Spotify -> Master: volume in Soloist's event stream
#   Master -> Spotify: Master is polled every second
# /tmp/volume-sync holds the last value set by either side, so our own change
# coming back from the other side is not bounced again.
C="/data/opt/soloist/bin/soloist ctl -w 127.0.0.1:9090"
LAST=/tmp/volume-sync

master() { amixer -c 0 sget Master | awk -F'[][%]' '/%/ { print $2; exit }'; }

master > "$LAST"
# the speaker's volume wins at start: bring the Spotify slider to it first
$C volume "$(cat "$LAST")" >/dev/null 2>&1
# stopping this script must also stop the poller and "ctl trace" below
# (start-stop-daemon -b gives us our own process group)
trap 'trap - TERM; kill 0' TERM

# Master -> Spotify
(
  while :; do
    sleep 1
    m=$(master)
    [ -n "$m" ] && [ "$m" != "$(cat "$LAST" 2>/dev/null)" ] || continue
    echo "$m" > "$LAST"
    $C volume "$m" >/dev/null 2>&1
  done
) &

# Spotify -> Master
while :; do
  $C trace 2>/dev/null | while read -r ts json; do
    v=$(printf '%s' "$json" | grep -o '"volume":[0-9]*' | head -1 | cut -d: -f2)
    [ -n "$v" ] && [ "$v" != "$(cat "$LAST" 2>/dev/null)" ] || continue
    amixer -q -c 0 sset Master "$v%"
    # remember what Master actually became (percent -> 0..255 -> percent may
    # round by 1), or the poller would push the rounded value back to Spotify
    master > "$LAST"
  done &
  wait $!   # in the background: a TERM trap fires during wait, not during a pipeline
  sleep 3
done
