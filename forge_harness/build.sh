#!/bin/sh
# Compiles the harness against the installed Forge jar into build/.
set -e
cd "$(dirname "$0")"
JDK=${JDK:-/opt/homebrew/opt/openjdk@21/bin}
FORGE_JAR=${FORGE_JAR:-$HOME/sandbox/forge/forge-gui-desktop-2.0.16-jar-with-dependencies.jar}
rm -rf build && mkdir -p build
"$JDK/javac" -nowarn -encoding UTF-8 -cp "$FORGE_JAR" -d build $(find src -name '*.java')
echo "built into $(pwd)/build"
