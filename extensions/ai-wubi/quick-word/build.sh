#!/bin/bash
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
svc="$stage/root/Library/Services/NovaWubiWords.service/Contents"
sup="$stage/root/Library/Application Support/NovaWubiWords"
mkdir -p "$svc/MacOS" "$svc/Resources" "$stage/scripts" "$sup"
swiftc -O service.swift -o "$svc/MacOS/NovaWubiWords"
swiftc -O configure.swift -o "$sup/configure"
cp Info.plist "$svc/"
cp word.rb "$svc/Resources/"
install -m 755 postinstall "$stage/scripts/"
pkgbuild --root "$stage/root" --scripts "$stage/scripts" --identifier org.novaaiwubi.word-service --version 1.0.1 --install-location / Nova-Wubi-Quick-Word.pkg
