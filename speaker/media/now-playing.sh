#!/bin/sh
# "Алиса, что сейчас играет?" — when Spotify or AirPlay is playing, answer for
# Alice: cancel her own reply and say the track. Otherwise Alice answers herself.
# alice-text prints every final recognized phrase (and "@state N" lines).
D=/data/opt/media
C="/data/opt/soloist/bin/soloist ctl -w 127.0.0.1:9090"
LOG=/tmp/now-playing.log

answer() {
  j=$($C now --json 2>/dev/null)
  if printf '%s' "$j" | /opt/bin/jq -e '.status == "playing"' >/dev/null 2>&1; then
    printf '%s' "$j" | /opt/bin/jq -r '
      .item.decorations as $d
      | "Сейчас играет: \([$d.creators[]?.entity.decorations.identity.name] | join(", ")), «\($d.identity.name)»"
        + (if $d.parent.entity.decorations.identity.name then
             ", альбом «\($d.parent.entity.decorations.identity.name)»" else "" end)'
  elif [ -f /run/airplay/active ]; then
    echo "Сейчас играет музыка по AirPlay"
  fi
}

# stopping this script must also stop the alice-text pipeline below
# (start-stop-daemon -b gives us our own process group)
trap 'trap - TERM; kill 0' TERM
while :; do
  "$D/bin/alice-text" | while read -r line; do
    case "$line" in
      "@state "*) continue ;;
    esac
    lower=$(printf '%s' "$line" | LC_ALL=ru_RU.UTF-8 /opt/bin/gawk '{ print tolower($0) }')
    case "$lower" in
      *"что сейчас играет"*|*"что играет"*|*"что это играет"*|*"что за песня"*|*"что за трек"*|*"какая это песня"*|*"какая песня играет"*|*"кто поёт"*|*"кто поет"*)
        text=$(answer)
        [ -n "$text" ] || continue        # nothing of ours plays: Alice answers
        "$D/bin/alice-say" --cancel
        echo "$(date '+%F %T') $line -> $text" >> "$LOG"
        : > /tmp/soloist-say               # the voice bridge leaves our answer alone
        "$D/bin/alice-say" "$text"
        ( sleep 8; rm -f /tmp/soloist-say ) & ;;
    esac
  done &
  wait $!   # in the background: a TERM trap fires during wait, not during a pipeline
  sleep 2
done
