#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
#
# build-toolchain.sh <out dir> <gunyah-support-scripts dir>
#
# Build what the Gunyah hypervisor, resource manager and C runtime builds
# need, the steps of gunyah-support-scripts (scripts/core-utils) with the LLVM
# release binaries instead of an LLVM built from source:
#   <out>/llvm      LLVM $LLVM_VERSION (Linux x86-64 release) with a musl libc
#                   (aarch64-linux-gnu/libc) and the compiler-rt builtins for
#                   aarch64-linux-gnu: the LLVM= of the builds
#   <out>/sysroot   libfdt and the Gunyah-patched QCBOR decoder: LOCAL_SYSROOT=
#   <out>/venv      the Python tools of configure.py (lark-parser, CT3 for
#                   Cheetah, pyelftools)
# musl and libfdt are built with ${CROSS_COMPILE}gcc (default
# aarch64-linux-gnu-). Sources are fetched to <out>/src.
set -euo pipefail

OUT=$(realpath -m "$1")
SUPPORT=$(realpath "$2")
CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
LLVM_VERSION=${LLVM_VERSION:-22.1.0}
MUSL_VERSION=v1.1.24
MUSL_COMMIT=ea9525c8bcf6170df59364c4bcd616de1acf8703
QCBOR_VERSION=v1.2
DTC_VERSION=v1.6.1
JOBS=$(nproc)

LLVM=$OUT/llvm
SYSROOT=$OUT/sysroot
SRC=$OUT/src
mkdir -p "$SRC"

clone() { # <dir> <tag> <url> [git clone options]
	local d=$1 t=$2 u=$3
	shift 3
	[ -d "$SRC/$d" ] || git clone -q -c advice.detachedHead=false \
		--depth=1 -b "$t" "$@" "$u" "$SRC/$d"
}

if [ ! -x "$LLVM/bin/clang" ]; then
	echo "build-toolchain.sh: LLVM $LLVM_VERSION"
	rm -rf "$LLVM" "$OUT/llvm.tar.xz"
	curl -sSfL -o "$OUT/llvm.tar.xz" \
		"https://github.com/llvm/llvm-project/releases/download/llvmorg-$LLVM_VERSION/LLVM-$LLVM_VERSION-Linux-X64.tar.xz"
	mkdir -p "$LLVM"
	tar xf "$OUT/llvm.tar.xz" -C "$LLVM" --strip-components=1
	rm "$OUT/llvm.tar.xz"
fi
CLANG_DIR=$LLVM/lib/clang/${LLVM_VERSION%%.*}

# The resource manager and the C runtime link as static PIEs, and a cross
# compiler need not default to PIC as the distro one does
MUSL_CFLAGS="-march=armv8.5-a+rng -fPIC"
MUSL=$LLVM/aarch64-linux-gnu/libc
if [ "$(cat "$MUSL/.cflags" 2>/dev/null)" != "$MUSL_CFLAGS" ]; then
	echo "build-toolchain.sh: musl $MUSL_VERSION"
	# git.musl-libc.org drops connections at times: fall back to a mirror,
	# and check that either gives the release commit
	clone musl $MUSL_VERSION https://git.musl-libc.org/git/musl ||
		GIT_TERMINAL_PROMPT=0 clone musl $MUSL_VERSION https://github.com/kraj/musl.git
	if [ "$(git -C "$SRC/musl" rev-parse HEAD)" != $MUSL_COMMIT ]; then
		echo "build-toolchain.sh: musl $MUSL_VERSION is not $MUSL_COMMIT" >&2
		exit 1
	fi
	rm -rf "$SRC/musl/build" "$MUSL"
	mkdir "$SRC/musl/build"
	(cd "$SRC/musl/build" &&
		CROSS_COMPILE=$CROSS_COMPILE CFLAGS="$MUSL_CFLAGS" \
		LDFLAGS="-static" ../configure \
			--prefix="$MUSL" --syslibdir="$MUSL/lib" \
			--build=aarch64-linux-gnu --target=aarch64-linux-gnu \
			--enable-debug --disable-optimize >/dev/null &&
		make -j"$JOBS" >/dev/null && make install >/dev/null)
	echo "$MUSL_CFLAGS" > "$MUSL/.cflags"
fi

if [ ! -f "$CLANG_DIR/lib/linux/libclang_rt.builtins-aarch64.a" ]; then
	echo "build-toolchain.sh: compiler-rt builtins"
	clone llvm-project llvmorg-$LLVM_VERSION \
		https://github.com/llvm/llvm-project.git --filter=blob:none --sparse
	git -C "$SRC/llvm-project" sparse-checkout set \
		compiler-rt cmake llvm/cmake llvm/utils/llvm-lit third-party
	B=$SRC/llvm-project/compiler-rt/build
	rm -rf "$B"
	cmake -S "$SRC/llvm-project/compiler-rt" -B "$B" -G Ninja \
		-DCMAKE_SYSROOT="$MUSL" \
		-DCMAKE_AR="$LLVM/bin/llvm-ar" \
		-DCMAKE_NM="$LLVM/bin/llvm-nm" \
		-DCMAKE_RANLIB="$LLVM/bin/llvm-ranlib" \
		-DCMAKE_ASM_COMPILER="$LLVM/bin/clang" \
		-DCMAKE_ASM_FLAGS=--target=aarch64-linux-gnu \
		-DCMAKE_ASM_COMPILER_TARGET=aarch64-linux-gnu \
		-DCMAKE_C_COMPILER="$LLVM/bin/clang" \
		-DCMAKE_C_COMPILER_TARGET=aarch64-linux-gnu \
		-DCMAKE_CXX_COMPILER="$LLVM/bin/clang++" \
		-DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-gnu \
		-DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld \
		-DCMAKE_C_COMPILER_WORKS=1 -DCMAKE_CXX_COMPILER_WORKS=1 \
		-DCOMPILER_RT_BUILD_BUILTINS=ON \
		-DCOMPILER_RT_BUILD_LIBFUZZER=OFF \
		-DCOMPILER_RT_BUILD_MEMPROF=OFF \
		-DCOMPILER_RT_BUILD_PROFILE=OFF \
		-DCOMPILER_RT_BUILD_SANITIZERS=OFF \
		-DCOMPILER_RT_BUILD_XRAY=OFF \
		-DCOMPILER_RT_BUILD_ORC=OFF \
		-DCOMPILER_RT_BUILD_CTX_PROFILE=OFF \
		-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$CLANG_DIR" >/dev/null
	ninja -C "$B" install >/dev/null
fi

if [ ! -f "$SYSROOT/lib/libfdt.a" ]; then
	echo "build-toolchain.sh: libfdt $DTC_VERSION"
	clone dtc $DTC_VERSION https://github.com/dgibson/dtc.git
	# Cross build: dtc probes pkg-config for yaml-0.1 at parse time. Point
	# pkg-config at the target sysroot (via the environment, so the parse-time
	# $(shell ...) sees it) so it never finds a host libyaml and sets NO_YAML.
	PKG_CONFIG_LIBDIR="$SYSROOT/lib/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT" \
		make -C "$SRC/dtc" CC="${CROSS_COMPILE}gcc" NO_PYTHON=1 -j"$JOBS" \
		libfdt >/dev/null
	PKG_CONFIG_LIBDIR="$SYSROOT/lib/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT" \
		make -C "$SRC/dtc" CC="${CROSS_COMPILE}gcc" NO_PYTHON=1 \
		PREFIX="$SYSROOT" install-lib install-includes >/dev/null
fi

if [ ! -f "$SYSROOT/lib/libqcbor.a" ]; then
	echo "build-toolchain.sh: QCBOR $QCBOR_VERSION"
	if [ ! -d "$SRC/QCBOR" ]; then
		clone QCBOR $QCBOR_VERSION https://github.com/laurencelundblade/QCBOR.git
		git -C "$SRC/QCBOR" apply "$SUPPORT/scripts/core-utils/gunyah-qcbor.patch"
		# Warnings the newer clang adds under the decoder's -Weverything
		sed -i 's/^CFLAGS += -Wno-gcc-compat/CFLAGS += -Wno-unsafe-buffer-usage -Wno-shadow-header -Wno-gcc-compat/' \
			"$SRC/QCBOR/Makefile.hyp"
	fi
	(cd "$SRC/QCBOR" && LLVM=$LLVM LOCAL_SYSROOT=$SYSROOT \
		make -f Makefile.hyp sysroot_decoder_lib >/dev/null)
	# The sysroot keeps the decoder headers under include/qcbor only
	rm -f "$SYSROOT/include/UsefulBuf.h"
fi

# CT3 is Cheetah3 renamed: the import hook of Cheetah3 3.2.6 breaks on
# Python 3.12
PYTOOLS="lark_parser==0.8.9 CT3==3.4.0.post5 pyelftools==0.26"
if [ "$(cat "$OUT/venv/.pytools" 2>/dev/null)" != "$PYTOOLS" ]; then
	echo "build-toolchain.sh: Python tools"
	rm -rf "$OUT/venv"
	python3 -m venv "$OUT/venv"
	# shellcheck disable=SC2086
	"$OUT/venv/bin/pip" install -q $PYTOOLS
	echo "$PYTOOLS" > "$OUT/venv/.pytools"
fi

echo "build-toolchain.sh: LLVM=$LLVM LOCAL_SYSROOT=$SYSROOT venv $OUT/venv"
