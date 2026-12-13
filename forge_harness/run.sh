#!/bin/sh
# Starts the harness: JSON requests on stdin, one JSON reply per line on stdout, logs on stderr.
# Forge loads res/ from the working directory, so it runs from the Forge install dir. user.home points at
# a private directory so Forge's preferences, logs and caches never touch the ones other Forge runs use.
HERE="$(cd "$(dirname "$0")" && pwd)"
JDK=${JDK:-/opt/homebrew/opt/openjdk@21/bin}
FORGE_DIR=${FORGE_DIR:-$HOME/sandbox/forge}
FORGE_JAR=${FORGE_JAR:-$FORGE_DIR/forge-gui-desktop-2.0.16-jar-with-dependencies.jar}
mkdir -p "$HERE/.forge-home"
cd "$FORGE_DIR" || exit 1
exec nice -n 10 "$JDK/java" ${HARNESS_JVM_OPTS:-} -Xmx1g -XX:+UseSerialGC -Djava.awt.headless=true \
  -Duser.home="$HERE/.forge-home" -Dfile.encoding=UTF-8 \
  -cp "$HERE/build:$FORGE_JAR" harness.Main "$@"
