# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026-present Team LibreELEC (https://libreelec.tv)

PKG_NAME="ps5-vcn-firmware"
PKG_VERSION="20260622"
PKG_SHA256="ac5f2182b0ddee7a2886bf1239a47b4027becd0c37a1b0b6cac1f335393302c9"
PKG_ARCH="x86_64"
PKG_LICENSE="LicenseRef-LICENSE.amdgpu"
PKG_SITE="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git"
PKG_URL="https://gitlab.com/kernel-firmware/linux-firmware/-/raw/${PKG_VERSION}/amdgpu/navi10_vcn.bin"
PKG_SOURCE_NAME="navi10_vcn-${PKG_VERSION}.bin"
PKG_LONGDESC="AMD VCN firmware patched for PlayStation 5 Oberon SoC"
PKG_TOOLCHAIN="manual"

unpack() {
  mkdir -p "${PKG_BUILD}"
    python3 "${PKG_DIR}/scripts/patch_vcn_navi10fw.py" \
      "${SOURCES}/${PKG_NAME}/${PKG_SOURCE_NAME}" \
      "${PKG_BUILD}/ps5_vcn.bin"
  echo "bbd15ab65e76178c2918e8224b6ab4ab1711f1b59d935ee131ab188a9712e596  ${PKG_BUILD}/ps5_vcn.bin" | sha256sum -c -
}
