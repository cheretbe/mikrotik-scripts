#!/bin/bash

if [ -f /usr/bin/apt ] ; then
  if ! curl -s -o /dev/null -w '' --connect-timeout 3 "http://${1}"; then
    echo "ERROR: apt-cacher-ng proxy is not reachable at ${1}" >&2
    exit 1
  fi

cat <<-EOF >/etc/apt/apt.conf.d/02proxy
  Acquire::http::proxy "http://${1}";
  Acquire::ftp::proxy "${1}";
EOF
fi
