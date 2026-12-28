# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-v6dns-policy
PKG_VERSION:=1.0.0
PKG_RELEASE:=10
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=IPv6 & DNS Policy Manager
LUCI_DESCRIPTION:=Visual IPv6 allowlist, forced A/AAAA overrides, custom DNS forwarding, and managed MosDNS v5 controller for OpenWrt 25.12.
LUCI_DEPENDS:=+flock +luci-base +rpcd +rpcd-mod-ucode +ucode +ucode-mod-uci +ucode-mod-fs +mosdns +bind-dig +nftables-json +xwrt-ipv6
LUCI_PKGARCH:=all

define Package/$(PKG_NAME)/conffiles
/etc/config/v6dns_policy
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
