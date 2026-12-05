#!/bin/sh
# AirPlay watchdog for the standalone receiver in /data/opt/airplay.
# shairport-sync registers its AirPlay service in avahi only once, at start.
# If avahi restarts later, the service silently disappears from the network.
# Restart the stack when avahi is newer than shairport-sync or a daemon died.
LOG=/tmp/airplay-watchdog.log
AIRPLAY=/data/opt/airplay/airplay.sh

# process start time in clock ticks since boot (field 22 of /proc/PID/stat)
start_of() {
  pid=$(pidof "$1" | awk '{print $1}')
  [ -n "$pid" ] && awk '{print $22}' "/proc/$pid/stat" 2>/dev/null
}

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

SOLOIST=/data/opt/soloist/soloist.sh
RESUME=/data/opt/soloist/scripts/resume.sh
quiet=

JQ=/opt/bin/jq
ctl() { /data/opt/soloist/bin/soloist ctl -w 127.0.0.1:9090 "$@"; }

restart_soloist() {
  log "$1: restarting soloist"
  $RESUME save
  $SOLOIST restart
  $RESUME restore &
  quiet=
}

log "started"
# right after a boot (the nightly reboot): what played before is pending, so
# "продолжи" / "включи музыку" brings it back
[ "$(cut -d. -f1 /proc/uptime)" -lt 600 ] && $RESUME restore &
while :; do
  sleep 30
  # Soloist grows (~1 MB/min while playing) and the speaker has no swap:
  # restart it before memory runs out (the whole speaker, Alice included,
  # hangs when it does). Below 40 MB: when nothing plays (a skip or a pause
  # looks like that for a moment, so it must still be quiet on the next
  # check), or while playing at the end of the track, so the ~8 s gap falls
  # between songs. Below 18 MB: right away. resume.sh brings back what was
  # playing (or paused) after the restart.
  avail=$(awk '/MemAvailable/ {print int($2 / 1024)}' /proc/meminfo)
  if [ -x "$SOLOIST" ] && [ "$avail" -lt 40 ]; then
    now=$(ctl now --json 2>/dev/null)
    if [ "$avail" -lt 18 ]; then
      restart_soloist "low memory (${avail} MB available)"
    elif ! printf '%s' "$now" | $JQ -e '.status == "playing" or .status == "buffering"' >/dev/null 2>&1; then
      if [ -n "$quiet" ]; then restart_soloist "low memory (${avail} MB available), nothing plays"; else quiet=1; fi
    else
      quiet=
      # seconds left in the track; the next check is 30 s away
      left=$(printf '%s' "$now" | $JQ -r --argjson t "$(date +%s)000" '
        ((.item.decorations.playback.duration_ms // 0) - .position.position_ms
         - (if .position.speed > 0 then $t - .position.timestamp_ms else 0 end)) / 1000 | floor' 2>/dev/null)
      if [ -n "$left" ] && [ "$left" -lt 40 ]; then
        track=$(printf '%s' "$now" | $JQ -r '.item.uri')
        i=0
        while [ $i -lt $((left + 15)) ] && [ "$(ctl now --json 2>/dev/null | $JQ -r '.item.uri')" = "$track" ]; do
          sleep 1; i=$((i + 1))
        done
        restart_soloist "low memory (${avail} MB available), between tracks"
      fi
    fi
  fi
  # The firmware's kernel leaks a little memory (~15-20 MB a day), so after
  # some days Soloist restarts every few minutes. Reboot the speaker every
  # night at 01:xx UTC, when neither Spotify nor AirPlay
  # plays (up more than 2 hours: not twice in one night).
  if [ "$(cut -d. -f1 /proc/uptime)" -gt 7200 ] && [ "$(date -u +%H)" = 01 ] \
     && [ ! -f /run/airplay/active ] \
     && ! /data/opt/soloist/bin/soloist ctl -w 127.0.0.1:9090 now 2>/dev/null | grep -q playing; then
    log "up $(( $(cut -d. -f1 /proc/uptime) / 86400 )) days, nothing plays: nightly reboot"
    $RESUME save
    sync
    reboot
  fi
  # Soloist, its voice bridge and audio loop: start whatever is not running
  if [ -x "$SOLOIST" ] && $SOLOIST status | grep -q stopped; then
    log "soloist: $($SOLOIST status | grep stopped | tr '\n' ' ')- starting"
    $SOLOIST start
  fi
  [ -x "$AIRPLAY" ] || continue
  a=$(start_of avahi-daemon)
  s=$(start_of shairport-sync)
  if [ -z "$a" ] || [ -z "$s" ]; then
    log "avahi or shairport-sync not running, restarting AirPlay"
    $AIRPLAY restart
  elif [ "$a" -gt "$s" ]; then
    log "avahi restarted after shairport-sync ($a > $s), restarting AirPlay"
    $AIRPLAY restart
  fi
done
