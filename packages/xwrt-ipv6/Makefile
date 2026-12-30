# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk

PKG_NAME:=xwrt-ipv6
PKG_RELEASE:=6
PKG_BUILD_FLAGS:=lto gc-sections
PKG_ASLR_PIE_REGULAR:=1
PKG_LICENSE:=GPL-2.0-only

include $(INCLUDE_DIR)/package.mk

TARGET_CFLAGS += -O2

define Package/xwrt-ipv6
  SECTION:=net
  CATEGORY:=Network
  TITLE:=XWRT directed IPv6 advertisements and connection cleanup
  DEPENDS:=+libmnl +libnetfilter-conntrack +kmod-nf-conntrack-netlink +ucode-mod-rtnl +ucode-mod-uloop +ucode-mod-ubus +ip-full
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall -Wextra \
		-o $(PKG_BUILD_DIR)/xwrt-grants $(PKG_BUILD_DIR)/xwrt-grants.c $(TARGET_LDFLAGS) -lmnl
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall -Wextra \
		-o $(PKG_BUILD_DIR)/xwrt-fake $(PKG_BUILD_DIR)/xwrt-fake.c $(TARGET_LDFLAGS)
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall -Wextra \
		-o $(PKG_BUILD_DIR)/xwrt6ctl $(PKG_BUILD_DIR)/xwrt6ctl.c $(TARGET_LDFLAGS) -lnetfilter_conntrack
endef

define Package/xwrt-ipv6/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/xwrt6ctl $(1)/usr/sbin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/xwrt-fake $(1)/usr/sbin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/xwrt-grants $(1)/usr/sbin/
	$(CP) ./root/* $(1)/
	$(INSTALL_DATA) ./root/usr/share/xwrt-ipv6/fake.json $(1)/usr/share/xwrt-ipv6/fake.default
endef

$(eval $(call BuildPackage,xwrt-ipv6))
