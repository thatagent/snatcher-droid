#!/bin/bash
# Usage: probe.sh <app url> [cookie jar]. Prints statuses only.
base=$1; jar=${2:-/dev/null}
probe() {
  local out; out=$(mktemp)
  local h; h=$(printf '{"accept":"text/html,application/xml,application/json","user-agent":"LoliSnatcher_Droid/2.5.3"}' | base64 -w0 | tr '+/' '-_' | tr -d '=')
  local s; s=$(curl -s --compressed -m 25 -b "$jar" -o "$out" -w '%{http_code}' -G --data-urlencode "url=$1" -H 'sec-fetch-site: same-origin' -H "x-losn-headers: $h" "$base/proxy" || true)
  local note; note=$(grep -aoiE 'missing authentication|just a moment|attention required|you have been blocked|error code: [0-9]+|access denied|failed to reach[^<]*' "$out" | head -1)
  printf '%s %7s  %s  %s\n' "$s" "$(stat -c %s "$out")" "$(echo "$1" | cut -d/ -f3)" "$note"; rm -f "$out"
}
export -f probe; export base jar
printf '%s\n' \
 'https://api.rule34.xxx/index.php?page=dapi&s=post&q=index&limit=1' 'https://api.rule34.xxx/autocomplete.php?q=cat' 'https://api-cdn.rule34.xxx/' 'https://wimg.rule34.xxx/' 'https://rule34.xxx/favicon.ico' \
 'https://gelbooru.com/index.php?page=dapi&s=post&q=index&limit=1&json=1' 'https://danbooru.donmai.us/posts.json?limit=1&tags=rating:general' 'https://e621.net/posts.json?limit=1&tags=rating:s' 'https://yande.re/post.json?limit=1&tags=rating:s' 'https://konachan.net/post.json?limit=1&tags=rating:s' \
 'https://safebooru.org/index.php?page=dapi&s=post&q=index&limit=1' 'https://derpibooru.org/api/v1/json/search/images?q=safe&per_page=1' 'https://tbib.org/index.php?page=dapi&s=post&q=index&limit=1&tags=rating:safe' 'https://lolibooru.moe/post.json?limit=1&tags=rating:s' 'https://sankakuapi.com/posts?limit=1&tags=rating:safe' 'https://api.ipify.org/' \
 | xargs -d '\n' -P 6 -I{} bash -c 'probe "$1"' _ {} | sort -k3
