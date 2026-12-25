# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-onboarding
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=NovaXWRT Quick Setup Wizard
LUCI_DESCRIPTION:=One-screen first-boot onboarding wizard for NovaXWRT with automatic redirect, WAN/PPPoE/WISP/Side-Router setup, Wi-Fi 7 config, and root password setup.
LUCI_DEPENDS:=+luci-base +rpcd +rpcd-mod-ucode +ucode +ucode-mod-uci +ucode-mod-fs +ucode-mod-ubus
LUCI_PKGARCH:=all

define Package/$(PKG_NAME)/conffiles
/etc/config/onboarding
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
