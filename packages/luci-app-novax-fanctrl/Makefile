# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-novax-fanctrl
PKG_VERSION:=1.0.0
PKG_RELEASE:=3
PKG_LICENSE:=GPL-2.0-only

LUCI_TITLE:=XWRT Fan Control
LUCI_DESCRIPTION:=Native OpenWrt 25.12 JS + ucode PWM fan controller with silent thermal curve and kernel thermal protection safety.
LUCI_DEPENDS:=+luci-base +rpcd +rpcd-mod-ucode +ucode +ucode-mod-uci +ucode-mod-fs +ucode-mod-uloop +coreutils-timeout
LUCI_PKGARCH:=all

define Package/$(PKG_NAME)/conffiles
/etc/config/fanctrl
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
