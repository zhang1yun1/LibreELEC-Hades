# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026-present Team LibreELEC (https://libreelec.tv)

PKG_NAME="ps5-mwifiex"
PKG_VERSION="a5fe4e194bf99315e349d81d77d6dfacec70757a"
PKG_SHA256="c3407462c862ee06cd2867bb508c605d7ce939e065057dfc47a654aafb76029e"
PKG_ARCH="x86_64"
PKG_LICENSE="GPL-2.0-only"
PKG_SITE="https://github.com/ps5-linux/ps5-linux-mwifiex"
PKG_URL="https://github.com/nxp-imx/mwifiex/archive/${PKG_VERSION}.tar.gz"
PKG_DEPENDS_TARGET="toolchain linux"
PKG_NEED_UNPACK="${LINUX_DEPENDS}"
PKG_IS_KERNEL_PKG="yes"
PKG_LONGDESC="NXP IW620 Wi-Fi driver patched for PlayStation 5"
PKG_TOOLCHAIN="manual"

make_target() {
  kernel_make -C "${PKG_BUILD}" PWD="${PKG_BUILD}" KERNELDIR="$(kernel_path)"
}

makeinstall_target() {
  mkdir -p "${INSTALL}/$(get_full_module_dir)/kernel/drivers/net/wireless/nxp"
    cp -p "${PKG_BUILD}/mlan.ko" "${PKG_BUILD}/moal.ko" \
      "${INSTALL}/$(get_full_module_dir)/kernel/drivers/net/wireless/nxp/"
}
