#!/bin/sh
# Voice commands for the track Spotify is playing, answered instead of Alice:
#   "поставь лайк", "лайкни", "добавь в любимые", "мне нравится"  -> like it
#   "убери лайк", "убери из любимых"; "дизлайк", "мне не нравится" (+ next)
#   "включи радио", "включи похожее", "радио по этому треку"      -> track radio
#   "радио по исполнителю", "радио этого исполнителя"            -> artist radio
#   "включи перемешивание", "случайный порядок" / "выключи перемешивание",
#   "по порядку"                                                  -> shuffle on/off
#   "включи радио Орфей" (an FM station: Alice's)                -> pause Spotify
#   "продолжи", "плей" after the watchdog restarted Soloist while paused
#   -> what played before (otherwise the voice bridge resumes as usual)
# search_and_play.sh asks "spotify-voice.sh --match <phrase>" first, so the
# voice bridge doesn't also search for a song called "лайк".
D=/data/opt/media
S=/data/opt/soloist
LOG=/tmp/spotify-voice.log
CURL="/opt/bin/curl -s -m 10 --socks5-hostname 192.168.8.111:10808"
JQ=/opt/bin/jq

ctl() { LD_LIBRARY_PATH="$S/lib64" "$S/bin/soloist" ctl -w 127.0.0.1:9090 "$@"; }

# match PHRASE: prints the action (like, unlike, dislike, radio, artist-radio,
# shuffle-on, shuffle-off) or nothing
match() {
  printf '%s' "$1" | LC_ALL=ru_RU.UTF-8 /opt/bin/gawk '{
    s = tolower($0); gsub(/ё/, "е", s); gsub(/[^а-яa-z0-9 -]/, " ", s)
    gsub(/  +/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
    sub(/^(алиса )+/, "", s); sub(/ пожалуйста$/, "", s); sub(/^пожалуйста /, "", s)
    it = "( (это|этот трек|эту песню|этой песне|этому треку|трек|песню|его|ее))?"
    # "включи / сделай / запусти ..." in front of radio and shuffle phrases
    go = "^((включи|включай|вруби|запусти|поставь|сделай|создай|сыграй|давай|хочу|можешь включить|можешь сделать|ну) )*"
    fav = "(мои )?(лайки|любимые|любимое|избранное|понравившиеся|медиатеку|библиотеку)"
    if (s ~ "^(поставь |ставь |дай |кинь )?(лайк|лайкос)" it "$" || s ~ /^лайкни/ \
        || s ~ "^(добавь|сохрани|закинь|кинь|запиши)" it " в " fav "$" \
        || s ~ /^(сохрани|запомни) (этот трек|эту песню|трек|песню)$/ || s ~ /^в (лайки|любимые|избранное)$/ \
        || s ~ /^(мне )?(нравится|очень нравится|понравилось)( этот трек| эта песня| это| эта| песня| трек)?$/)
      print "like"
    else if (s ~ "^(убери|удали|сними|отмени)( этот| мой)? лайк$" || s ~ "^(убери|удали)" it " из " \
             "(лайков|любимых|избранного|понравившихся|медиатеки|библиотеки)$")
      print "unlike"
    else if (s ~ /^(дизлайк|поставь дизлайк|мне не нравится( этот трек| эта песня| это)?|не нравится)$/)
      print "dislike"
    else if (s ~ go "(радио|волну) (по |этого |этой |от |на основе )?(исполнител|артист|групп)")
      print "artist-radio"
    else if (s ~ go "(радио|мое радио|волну|похожее|похожие треки|похожие песни|похожую музыку|что-нибудь похожее|что-то похожее|что-то такое же|еще такого|еще такое|такое же)( (по|на|от) (этому |этой |этот |эту )?(треку|песне|трек|песню)| на основе (этого трека|этой песни|трека|песни)| по этому| к этому| из этого трека)?$")
      print "radio"
    else if (s ~ /^(выключи|отключи|убери|отмени) (перемешивание|случайный порядок|шафл|шаффл)$/ \
             || s ~ go "(играй )?по порядку$" || s ~ /^не перемешивай$/)
      print "shuffle-off"
    else if (s ~ go "(перемешивание|случайный порядок|в случайном порядке|вперемешку|шафл|шаффл)$" \
             || s ~ /^перемешай( треки| песни| все)?$/)
      print "shuffle-on"
    else if (s ~ go "радио [а-яa-z0-9]")
      print "fm"
    else if (s ~ /^(продолжи|продолжай|играй дальше|играй|плей|play|сними с паузы|сними паузу|возобнови|сыграй дальше)( музыку| воспроизведение| трек)?$/)
      print "resume"
  }'
}

if [ "$1" = --match ]; then
  [ -n "$(match "$2")" ]
  exit
fi

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

say() {
  log "say: $1"
  : > /tmp/soloist-say                 # the voice bridge leaves our answer alone
  "$D/bin/alice-say" "$1" >/dev/null 2>&1
  ( sleep $(( 4 + ${#1} / 20 )); rm -f /tmp/soloist-say ) &
}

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

# library METHOD URI: GET -> "true"/"false", PUT adds, DELETE removes; prints the HTTP code for PUT/DELETE
library() {
  ut=$(user_token) || return 1
  if [ "$1" = GET ]; then
    $CURL -H "Authorization: Bearer $ut" "https://api.spotify.com/v1/me/library/contains?uris=$2" | $JQ -r '.[0]'
  else
    $CURL -o /dev/null -w '%{http_code}' -X "$1" -H "Authorization: Bearer $ut" "https://api.spotify.com/v1/me/library?uris=$2"
  fi
}

handle() {
  action=$1
  now=$(ctl now --json 2>/dev/null)
  uri=$(printf '%s' "$now" | $JQ -r '.item.uri // empty' 2>/dev/null)
  if [ -z "$uri" ]; then
    [ -f /run/airplay/active ] && say "Это AirPlay, им я управлять не могу" || say "Сейчас в Spotify ничего не играет"
    return
  fi
  title=$(printf '%s' "$now" | $JQ -r '.item.decorations.identity.name')
  artist=$(printf '%s' "$now" | $JQ -r '[.item.decorations.creators[]?.entity.decorations.identity.name] | join(", ")')
  artist_uri=$(printf '%s' "$now" | $JQ -r '.item.decorations.creators[0].entity.uri // empty')
  case $action in
    like)
      case "$uri" in spotify:track:*) ;; *) say "Этот трек в любимые не добавить"; return ;; esac
      if [ "$(library GET "$uri")" = true ]; then
        say "Уже в любимых"
      elif [ "$(library PUT "$uri")" = 200 ]; then
        say "Добавила в любимые: $artist, «$title»"
      else
        say "Не получилось добавить в любимые"
      fi ;;
    unlike|dislike)
      if [ "$(library GET "$uri")" = true ]; then
        [ "$(library DELETE "$uri")" = 200 ] && msg="Убрала из любимых" || msg="Не получилось убрать из любимых"
      else
        msg=$([ $action = unlike ] && echo "Этого трека нет в любимых" || echo "Хорошо")
      fi
      if [ $action = dislike ]; then
        say "$msg, переключаю"
        ctl next >/dev/null 2>&1
      else
        say "$msg"
      fi ;;
    radio)
      say "Включаю радио по треку «$title»"
      ctl activate >/dev/null 2>&1
      ctl play "spotify:station:track:${uri##*:}" >/dev/null 2>&1 ;;
    artist-radio)
      [ -n "$artist_uri" ] || { say "Не знаю, кто это поёт"; return; }
      say "Включаю радио по исполнителю $artist"
      ctl activate >/dev/null 2>&1
      ctl play "spotify:station:artist:${artist_uri##*:}" >/dev/null 2>&1 ;;
    shuffle-on|shuffle-off)
      case "$(printf '%s' "$now" | $JQ -r '.context.uri // empty')" in
        spotify:station:*) say "В радио порядок выбирает Spotify, перемешать нельзя"; return ;;
      esac
      # shuffle only sticks on the active device
      ctl activate >/dev/null 2>&1
      if ctl shuffle "${action#shuffle-}" >/dev/null 2>&1; then
        [ $action = shuffle-on ] && say "Перемешиваю" || say "Играю по порядку"
      else
        say "Не получилось"
      fi ;;
  esac
}

# stopping this script must also stop the alice-text pipeline below
# (start-stop-daemon -b gives us our own process group)
trap 'trap - TERM; kill 0' TERM
while :; do
  "$D/bin/alice-text" | while read -r line; do
    case "$line" in "@state "*) continue ;; esac
    action=$(match "$line")
    [ -n "$action" ] || continue
    # "включи радио Орфей": Alice plays the station herself (the voice bridge
    # leaves it to her); Spotify just has to make room
    if [ $action = fm ]; then
      log "$line -> fm: pausing Spotify for Alice"
      ctl pause >/dev/null 2>&1 &
      continue
    fi
    if [ $action = resume ]; then
      [ -f /tmp/soloist-resume-pending ] || continue
      "$D/bin/alice-say" --cancel
      log "$line -> resume"
      /data/opt/soloist/scripts/resume.sh pending &
      continue
    fi
    "$D/bin/alice-say" --cancel
    log "$line -> $action"
    handle "$action" &
  done &
  wait $!   # in the background: a TERM trap fires during wait, not during a pipeline
  sleep 2
done
