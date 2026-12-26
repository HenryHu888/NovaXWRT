# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-onboarding
PKG_VERSION:=2.0.0
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=NovaXWRT Quick Setup Wizard
LUCI_DESCRIPTION:=Offline first-boot setup for NovaXWRT with automatic redirect, WAN/PPPoE/WISP/Side-Router setup, Wi-Fi 7 config, and root password setup.
LUCI_DEPENDS:=+luci-base +rpcd +rpcd-mod-ucode +ucode +ucode-mod-uci +ucode-mod-fs +ucode-mod-ubus +ucode-mod-uloop +curl +ca-bundle +bind-dig +flock
LUCI_PKGARCH:=all
LUCI_MINIFY_CSS:=0

define Package/$(PKG_NAME)/conffiles
/etc/config/onboarding
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
