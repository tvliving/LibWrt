# 统一 ipk：只有显式 =y 才用 apk；=n 或 "is not set" 都走 opkg
ifeq ($(CONFIG_USE_APK),y)
  DEFAULT_PACKAGES += apk-openssl
else
  DEFAULT_PACKAGES += opkg
endif
