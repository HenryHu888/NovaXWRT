#!/usr/bin/env python3
"""Exercise PassWall 1's actual ACL generators with fake UCI, network and nft."""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

share = Path(sys.argv[1])
app, nft = [(share / file).read_text() for file in ('app.sh', 'nftables.sh')]


def function(source, key):
    return re.search(rf'^{key}\(\) \{{.*?^\}}', source, re.DOTALL | re.MULTILINE).group()


script = ''.join(function(app, key) + '\n' for key in ('need_shunt_rules', 'acl_app'))
for key in ('factor', 'REDIRECT', 'get_jump_nft', 'nft_rule_dual', 'load_acl'):
    script += function(nft, key) + '\n'
script += r"""
sid_a=nxdev_020000000101
sid_b=nxdev_020000000102
CONFIG=passwall ENABLED_ACLS=1 ENABLED_DEFAULT_ACL=1 CLIENT_PROXY=1 USE_TABLES=nftables NODE=main
PROXY_IPV6=1 TCP_PROXY_WAY=tproxy TCP_PROXY_MODE=proxy UDP_PROXY_MODE=proxy
TCP_REDIR_PORTS=1:65535 UDP_REDIR_PORTS=1:65535 TCP_PROXY_DROP_PORTS=disable UDP_PROXY_DROP_PORTS=443
TCP_NO_REDIR_PORTS=53,853 UDP_NO_REDIR_PORTS=53,853 TMP_PATH=$PWD TMP_ACL_PATH=$PWD/acl
NFTABLE_NAME="inet passwall" FWMARK=0x50005731 REDIR_PORT=1041 is_tproxy=1 nft_prerouting_chain=PSW_MANGLE
DIRECT_DNSMASQ_PORT=11440 DNS_REDIRECT_PORT=11400 CHN_LIST=direct
USE_PROXY_LIST=1 USE_GFW_LIST=1 USE_DIRECT_LIST=1 USE_BLOCK_LIST=1
NFTSET_BLACK=psw_black NFTSET_BLACK_STATIC=psw_black_static NFTSET_GFW=psw_gfw
NFTSET_WHITE=psw_white NFTSET_BLOCK=psw_block NFTSET_CHN=psw_chn
NFTSET_BLACK6=psw_black6 NFTSET_BLACK6_STATIC=psw_black6_static NFTSET_GFW6=psw_gfw6
NFTSET_WHITE6=psw_white6 NFTSET_BLOCK6=psw_block6 NFTSET_CHN6=psw_chn6
uci() {
    [ "$1" != -q ] || shift
    [ "$1" = show ] || return 1
    if [ "$2" = passwall ]; then
        printf 'passwall.%s=acl_rule\n' "$sid_a" "$sid_b"
        return
    fi
    local name mac ports mode
    if [ "$2" = "passwall.$sid_a" ]; then
        name=$sid_a mac=02:00:00:00:01:01 ports=1:65535 mode=0
    else
        name=$sid_b mac=02:00:00:00:01:02 ports=53,853 mode=1
    fi
    echo "$2=acl_rule"
    for field in enabled=1 sources=$mac remarks=$name novax_owner=devices_v1 interface=lan mode=$mode \
        use_global_config=0 tcp_no_redir_ports=$ports udp_no_redir_ports=$ports; do
        echo "$2.$field"
    done
    if [ "$mode" = 1 ]; then
        echo "$2.node=$choice"
        echo "$2.novax_route=$policy"
    fi
}
config_get_type() { [ "$1" != missing ] && echo nodes; }
config_n_get() {
    case "$2" in
        enabled) echo 1 ;;
        mode) [ "$1" = "$sid_a" ] && echo 0 || echo 1 ;;
        node) echo "$choice" ;;
        novax_route) echo "$policy" ;;
        default_node) echo "$fallback" ;;
        dns_redirect) echo 0 ;;
        novax_owner) echo devices_v1 ;;
        type) echo sing-box ;;
        protocol) [ "$1" = shunt ] && echo _shunt || echo socks ;;
        remarks) echo Lab ;;
        *) echo "$3" ;;
    esac
}
set_cache_var() { printf '%s' "$2" >"cache_$1"; }
get_cache_var() { [ ! -f "cache_$1" ] || cat "cache_$1"; }
set_cache_var ACL_GLOBAL_node main
set_cache_var ACL_GLOBAL_redir_port 1041
get_new_port() { echo "$1"; }
lua_api() { case "$1" in ip_or_mac*) echo mac ;; *) echo false ;; esac; }
network_get_device() { device=br-lan; }
network_get_gateway() { gateway=; }
has_1_65535() { [ "$1" = 1:65535 ]; }
normalize_dns() { echo "$1"; }
gen_nftset() { :; }
echolog() { :; }
run_singbox() { echo "singbox $*" >>calls; }
nft() { echo "$*" >>rules; }
choice=$1 policy=$2 fallback=$3
if [ "$policy" = split ]; then
    CHN_LIST=0 USE_PROXY_LIST=0 USE_GFW_LIST=0 USE_DIRECT_LIST=0
fi
[ "$choice" != disabled ] || ENABLED_DEFAULT_ACL=0
mkdir acl
load_acl
exit 0
"""

matrix = [(node, 'follow', '') for node in ('node', 'shunt', 'missing', 'disabled', 'main')]
matrix += [(node, mode, '') for node in ('node', 'default', 'missing') for mode in ('split', 'all')]
matrix += [('shunt', 'all', 'node'), ('shunt', 'all', '_direct'), ('shunt', 'split', '')]
for choice, mode, fallback in matrix:
    selected = 'main' if choice == 'default' else fallback if choice == 'shunt' and mode == 'all' else choice
    missing = selected in ('missing', '_direct')
    with tempfile.TemporaryDirectory() as work:
        path = Path(work)
        for prog in ['sed', 'grep', 'cut', 'awk', 'tr', 'ls', 'mkdir', 'expr', 'cat', 'md5sum', 'head']:
            (path / prog).symlink_to(shutil.which(prog))
        (path / 'rules').touch()
        (path / 'calls').touch()
        run = subprocess.run(['/bin/bash', '--noprofile', '--norc', '-c', script, 'test', choice, mode, fallback],
                             env={'PATH': work, 'LC_ALL': 'C'}, cwd=work, text=True, capture_output=True, check=True)
        assert not run.stderr, run.stderr
        rules = (path / 'rules').read_text()
        calls = (path / 'calls').read_text()
        assert 'dns_listen_port=' not in calls
        assert not re.search('PSW_DNS .*nxdev_', rules)
        if choice == 'disabled':
            assert not calls and 'nxdev_' not in rules
            continue
        port = '1041' if selected == 'main' else '11201'
        if missing:
            assert not calls
        elif selected != 'main':
            assert 'node=' + selected in calls and 'redir_port=' + port in calls, calls
        for family, chain, protocol, suffix in [
            ('ip', 'PSW_MANGLE', 'ip protocol ', ''),
            ('ip6', 'PSW_MANGLE_V6', 'meta l4proto ', '6'),
        ]:
            lines = [line for line in rules.splitlines() if ' ' + chain + ' ' in line]
            direct = [line for line in lines if 'nxdev_020000000101' in line]
            second = [line for line in lines if 'nxdev_020000000102' in line]
            assert direct and second, lines
            assert all('iifname br-lan ether saddr {02:00:00:00:01:01}' in line and 'tproxy' not in line for line in direct)
            assert all('iifname br-lan ether saddr {02:00:00:00:01:02}' in line for line in second)
            assert not any('@psw_nxdev_' in line for line in second)
            assert not any('udp dport {443}' in line for line in direct)
            for policy in (second, [line for line in lines if 'nxdev_' not in line]):
                reject = next(i for i, line in enumerate(policy) if 'udp dport {443} counter reject' in line)
                expect_white = mode != 'all' if policy is second else mode != 'split'
                assert any('@psw_white' + suffix + ' ' in line and 'return' in line for line in policy[:reject]) == expect_white
                assert any('@psw_block' + suffix in line and 'reject' in line for line in policy[:reject])
                assert not any('jump PSW_RULE' in line and protocol + 'udp' in line for line in policy[:reject])
                assert not any('tcp dport {443}' in line for line in policy)
            if mode == 'all':
                assert all('@psw_white' not in line and '@psw_chn' not in line for line in second)
            else:
                white = next(line for line in second if '@psw_white' + suffix + ' ' in line and 'return' in line)
            for proto in ('tcp', 'udp'):
                assert any(protocol + proto in line and 'return' in line for line in direct)
                flows = [line for line in second if protocol + proto in line]
                assert any('@psw_black' + suffix + ' ' in line for line in flows) == (mode != 'all')
                assert any('@psw_gfw' + suffix + ' ' in line for line in flows) == (mode != 'all')
                assert any('@psw_chn' + suffix + ' ' in line for line in flows) == (mode != 'all' and selected != 'shunt')
                forward = next(line for line in flows if 'jump PSW_RULE' in line and 'daddr' not in line)
                if mode != 'all':
                    assert second.index(white) < second.index(forward)
                if missing:
                    assert not any('tproxy' in line for line in flows)
                    drop = next(line for line in flows if 'meta mark 0x50005731 counter drop' in line)
                    assert flows.index(forward) < flows.index(drop)
                else:
                    assert any('tproxy ' + family + ' to :' + port in line for line in flows), flows
            default = next(line for line in lines if 'tproxy ' + family + ' to :1041' in line and 'nxdev_' not in line)
            assert lines.index(direct[0]) < lines.index(second[0]) < lines.index(default)
print('PASS dual-stack PassWall MAC ACLs, follow/all/split, direct/node/shunt/global, DNS, missing-node drop, disabled service')
