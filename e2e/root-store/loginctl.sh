#!/bin/bash
[ -e /tmp/w/no-session ] && exit 0
P="Id=1
User=2000
Name=e2eu
Remote=no
Seat=seat0
Display=:9
Type=x11
Class=user
Active=yes
State=active
LockedHint=no"
if [ "${1:-}" != show-session ]; then
  echo "SESSION  UID USER   SEAT  TTY"
  echo "      1 2000 e2eu   seat0 tty2"
  echo
  echo "1 sessions listed."
  exit 0
fi
shift
keys=""
while [ $# -gt 0 ]; do
  case "$1" in
    -p) keys="$keys $2"; shift ;;
    --property=*) keys="$keys ${1#--property=}" ;;
  esac
  shift
done
if [ -z "$keys" ]; then echo "$P"; else for k in $keys; do echo "$P" | grep "^$k="; done; fi
