# Web build together with the server it needs, see .github/BUILDING.md#web
FROM debian:stable-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends brotli ca-certificates curl git unzip xz-utils
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN git clone -q --depth 1 --branch "$(sed -n 's/^  flutter: \([0-9.]*\)$/\1/p' pubspec.yaml)" \
      https://github.com/flutter/flutter.git /opt/flutter
ENV PATH="/opt/flutter/bin:$PATH"
RUN flutter precache --web && flutter pub get --enforce-lockfile
COPY . .
RUN ./tool/build_censor_worker.sh \
  && flutter build web --no-web-resources-cdn --no-wasm-dry-run \
  && dart compile exe tool/web_server.dart -o /app/build/web_server
# The server uses these files instead of compressing for each request
RUN find build/web -type f -size +1k -regextype egrep -regex '.*\.(bin|css|html|js|json|mjs|onnx|otf|svg|ttf|wasm)' -print0 \
  | xargs -0 -P "$(nproc)" -I {} sh -c 'gzip -9kn "$1" && brotli -kq 11 "$1"' _ {}

FROM debian:stable-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/build/web_server /usr/local/bin/web_server
COPY --from=build /app/build/web /srv/web
USER nobody
ENV PORT=8080
EXPOSE 8080
# Containers are usually reachable by others, so don't start without a password
CMD ["sh", "-c", ": \"${LS_WEB_PASSWORD:?has to be set, at least 12 characters}\"; exec web_server --host 0.0.0.0 --port \"$PORT\" --dir /srv/web"]
