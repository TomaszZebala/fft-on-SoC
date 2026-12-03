#
# fftfreq: akwizycja z XADC -> fft_v1 (PL) -> wyznaczenie czestotliwosci.
#
# Zrodla nie sa kopiowane do recipe: jedyna kopia lezy w <repo>/app/fftfreq,
# a FILESEXTRAPATHS wskazuje ten katalog wzgledem polozenia recipe.
#

SUMMARY = "FFT frequency meter for fft_v1 on PYNQ-Z2"
SECTION = "PETALINUX/apps"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

# recipe: <repo>/Linux/fft_plnx/project-spec/meta-user/recipes-apps/fftfreq
FILESEXTRAPATHS:prepend := "${THISDIR}/../../../../../../app/fftfreq:"

SRC_URI = "file://fftfreq.c \
           file://Makefile \
          "

S = "${WORKDIR}"

do_compile() {
	oe_runmake
}

do_install() {
	install -d ${D}${bindir}
	install -m 0755 fftfreq ${D}${bindir}
}
