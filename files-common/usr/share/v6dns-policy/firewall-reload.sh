#!/bin/sh

[ -x /usr/sbin/v6dns-policy-apply ] && /usr/sbin/v6dns-policy-apply reload-fw
exit 0
