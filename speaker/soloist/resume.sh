#!/bin/sh
# Soloist forgets what it played when the watchdog restarts it (it does, every
# few hours: Soloist slowly eats the speaker's memory). Keep the playback
# state across the restart:
#   resume.sh save       before the restart: context, track, position, shuffle
#   resume.sh restore    after it: continue right away if it was playing,
#                        otherwise leave it pending
#   resume.sh pending    on "продолжи" / "включи музыку": restore a pending
#                        state; exit 1 if there is none
# Soloist's local API can only start a context from its beginning, so the
# restore goes through the Web API (context + track offset + position).
# Radio is started again from its seed track.
S=/data/opt/soloist
STATE=$S/data/resume.json
PENDING=/tmp/soloist-resume-pending
LOG=/tmp/soloist-resume.log
CURL="/opt/bin/curl -s -m 10 --socks5-hostname 192.168.8.111:10808"
JQ=/opt/bin/jq
NAME="Станция Мини"

ctl() { LD_LIBRARY_PATH="$S/lib64" "$S/bin/soloist" ctl -w 127.0.0.1:9090 "$@"; }
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# Access token on behalf of the user, shared with search_and_play.sh
user_token() {
  now=$(date +%s)
  if [ -f /tmp/spotify_user_token_exp ] && [ "$now" -lt "$(cat /tmp/spotify_user_token_exp)" ]; then
    cat /tmp/spotify_user_token
    return 0
  fi
  . "$S/etc/keys.env"
  [ -n "$REFRESH_TOKEN" ] || return 1
  ut=$($CURL -X POST "https://accounts.spotify.com/api/token" -u "$CLIENT_ID:$CLIENT_SECRET" \
    -d grant_type=refresh_token --data-urlencode "refresh_token=$REFRESH_TOKEN" | $JQ -r '.access_token // empty')
  [ -n "$ut" ] || return 1
  (umask 077; echo "$ut" > /tmp/spotify_user_token; echo $((now + 3300)) > /tmp/spotify_user_token_exp)
  echo "$ut"
}

save() {
  j=$(ctl now --json 2>/dev/null)
  # Soloist not answering (it is often why we restart it): keep the last state
  printf '%s' "$j" | $JQ -e '.item.uri // empty | startswith("spotify:")' >/dev/null 2>&1 || { log "nothing to save, keeping the last state"; return; }
  # position now = position at timestamp + time since, while playing
  printf '%s' "$j" | $JQ -c --argjson now "$(date +%s)000" '{
      context: (.context.uri // ""), track: .item.uri, shuffle: .options.shuffle, volume: .volume,
      playing: (.status == "playing" or .status == "buffering"),
      position: (.position.position_ms + (if .position.speed > 0 then $now - .position.timestamp_ms else 0 end) | floor)
    }' > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
  log "saved: $(cat "$STATE")"
}

# play_saved: start the saved context at the saved track and position on this device
play_saved() {
  [ -f "$STATE" ] || return 1
  ut=$(user_token) || { log "no user token"; return 1; }
  # right after the restart the device needs a few seconds to show up in Connect
  i=0
  while :; do
    dev=$($CURL -H "Authorization: Bearer $ut" https://api.spotify.com/v1/me/player/devices |
      $JQ -r --arg n "$NAME" '.devices[]? | select(.name == $n) | .id' | head -1)
    [ -n "$dev" ] && break
    i=$((i + 1)); [ $i -lt 15 ] || { log "device not in Connect"; return 1; }
    sleep 2
  done
  ctl activate >/dev/null 2>&1
  shuffle=$($JQ -r .shuffle "$STATE")
  context=$($JQ -r .context "$STATE")
  # radio: Soloist starts it again from the same seed
  case "$context" in
    spotify:station:*)
      ctl play "$context" >/dev/null 2>&1; code=$?
      log "restore: radio $context -> $code"
      return $code ;;
  esac
  # the context at the saved track and position; artist pages (and a track
  # the context no longer has) can only start from the top; no context at
  # all: just the track
  for shape in '{context_uri: .context, offset: {uri: .track}, position_ms: .position}' \
               '{context_uri: .context}' '{uris: [.track], position_ms: .position}'; do
    [ -n "$context" ] || [ "${shape#\{uris}" != "$shape" ] || continue
    body=$($JQ -c "$shape" "$STATE")
    code=$($CURL -o /dev/null -w '%{http_code}' -X PUT -H "Authorization: Bearer $ut" \
      -H "Content-Type: application/json" -d "$body" "https://api.spotify.com/v1/me/player/play?device_id=$dev")
    [ "$code" = 204 ] || [ "$code" = 200 ] && break
  done
  log "restore: $body -> HTTP $code"
  # a new context starts with shuffle off: set it once the context is there
  sleep 2
  [ "$shuffle" = true ] && ctl shuffle on >/dev/null 2>&1
  [ "$code" = 204 ] || [ "$code" = 200 ]
}

case "$1" in
  save)
    save ;;
  restore)
    rm -f "$PENDING"
    [ -f "$STATE" ] || exit 0
    # wait for Soloist to log in again
    i=0
    until ctl now --json 2>/dev/null | $JQ -e .status >/dev/null 2>&1; do
      i=$((i + 1)); [ $i -lt 45 ] || { log "soloist not up"; exit 1; }   # up to 90 s after a boot
      sleep 2
    done
    # a reboot leaves the speaker at full volume: back to what it was
    vol=$($JQ -r '.volume // empty' "$STATE")
    [ -n "$vol" ] && ctl volume "$vol" >/dev/null 2>&1 && log "volume back to $vol"
    if [ "$($JQ -r .playing "$STATE")" = true ]; then
      play_saved
    else
      : > "$PENDING"
      log "paused before the restart: pending"
    fi ;;
  pending)
    [ -f "$PENDING" ] || exit 1
    # something else is playing meanwhile (the app, a voice search): drop it
    if ctl now --json 2>/dev/null | $JQ -e '.status == "playing"' >/dev/null 2>&1; then
      rm -f "$PENDING"
      exit 1
    fi
    rm -f "$PENDING"
    play_saved ;;
  *)
    echo "usage: $0 save|restore|pending" >&2; exit 1 ;;
esac
