# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-novax-devices
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=NovaXWRT Client Devices
LUCI_DEPENDS:=+luci-base +luci-app-onboarding +rpcd-mod-ucode +rpcd-mod-iwinfo +ucode +ucode-mod-uci +ucode-mod-fs +ucode-mod-ubus +ucode-mod-uloop +ip-full +ip-bridge +coreutils-timeout +flock
LUCI_PKGARCH:=all
LUCI_MINIFY_CSS:=0

define Package/$(PKG_NAME)/conffiles
/etc/config/novax_devices
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
