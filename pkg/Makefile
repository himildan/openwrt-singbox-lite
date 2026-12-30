include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-singbox-lite
PKG_VERSION:=0.5.11
PKG_RELEASE:=1
PKG_LICENSE:=GPL-3.0
PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-singbox-lite
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=SingBox Lite - custom sing-box transparent proxy
  DEPENDS:=+luci-base +ucode +curl +kmod-nft-tproxy +kmod-nft-socket +ca-bundle
endef

define Package/luci-app-singbox-lite/description
  Minimal LuCI app around sing-box: subscription nodes, URLTest/manual
  selection, geosite/domain-suffix rules, per-rule DNS, core/geo updates.
endef

define Package/luci-app-singbox-lite/conffiles
/etc/config/singbox-lite
/etc/singbox-lite/nodes.json
endef

define Build/Compile
endef

define Package/luci-app-singbox-lite/install
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/singbox-lite
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/singbox-lite/*.js $(1)/www/luci-static/resources/view/singbox-lite/
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d $(1)/etc/uci-defaults $(1)/etc/singbox-lite
	$(INSTALL_BIN) ./root/etc/init.d/singbox-lite $(1)/etc/init.d/
	$(INSTALL_BIN) ./root/etc/uci-defaults/99-singbox-lite $(1)/etc/uci-defaults/
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d $(1)/usr/share/ucitrack
	$(INSTALL_DATA) ./root/usr/share/luci/menu.d/*.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DATA) ./root/usr/share/rpcd/acl.d/*.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_DATA) ./root/usr/share/ucitrack/*.json $(1)/usr/share/ucitrack/
	$(INSTALL_DIR) $(1)/usr/libexec/rpcd $(1)/usr/share/singbox-lite
	$(INSTALL_BIN) ./root/usr/libexec/rpcd/singbox-lite $(1)/usr/libexec/rpcd/
	$(INSTALL_DATA) ./root/usr/share/singbox-lite/*.uc $(1)/usr/share/singbox-lite/
	$(INSTALL_BIN) ./root/usr/share/singbox-lite/auto-update.sh $(1)/usr/share/singbox-lite/
endef

$(eval $(call BuildPackage,luci-app-singbox-lite))
