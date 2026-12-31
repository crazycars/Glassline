#!/usr/bin/env bash
# Зависимости порта под iOS/iPadOS: статические библиотеки в build/ios/sysroot[-sim].
# Запускается на macOS с Xcode (или его инструментами командной строки).
# Использование: ios/deps.sh [iphoneos|iphonesimulator] [arm64|x86_64]
#   iphoneos arm64          — устройства (по умолчанию)
#   iphonesimulator x86_64  — симулятор на Intel-хосте (дыра для CI-смоука без устройства)
# Версии библиотек — те же, что в android/deps.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
A=$ROOT/build/ios
SDKNAME=${1:-iphoneos}
ARCH=${2:-arm64}
MIN=14.0
case "$SDKNAME/$ARCH" in
iphoneos/arm64) P=$A/sysroot; MINFLAG="-miphoneos-version-min=$MIN"; OSTARGET=ios64-xcrun; FFARCH=arm64 ;;
iphonesimulator/arm64) P=$A/sysroot-sim; MINFLAG="-mios-simulator-version-min=$MIN"; OSTARGET=iossimulator64-xcrun; FFARCH=arm64 ;;
iphonesimulator/x86_64) P=$A/sysroot-sim; MINFLAG="-mios-simulator-version-min=$MIN"; OSTARGET=iossimulator-xcrun; FFARCH=x86_64 ;;
*) echo "неизвестная пара SDK/архитектура: $SDKNAME/$ARCH" >&2; exit 1 ;;
esac
SDK=$(xcrun --sdk "$SDKNAME" --show-sdk-path)
SRC=$A/src
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
mkdir -p "$SRC" "$P/lib/pkgconfig" "$A/deps-build" "$A/bin"

# brew на Intel-маках — Tier 3 и источник конфликтов link: meson/ninja берём через uvx или pip,
# gperf при надобности собираем сами (как android/deps.sh)
for tool in cmake make perl shasum curl xcrun; do
	command -v "$tool" > /dev/null || { echo "нет $tool (часть Xcode/системы)" >&2; exit 1; }
done
if command -v uvx > /dev/null; then
	cat > "$A/bin/meson" <<'EOF'
#!/bin/sh
exec uvx --from meson==1.6.1 meson "$@"
EOF
	cat > "$A/bin/ninja" <<'EOF'
#!/bin/sh
exec uvx --from ninja==1.11.1.3 ninja "$@"
EOF
elif python3 -m venv -h > /dev/null 2>&1; then
	# PEP 668: системный pip brew-python'а отказывает (--externally-managed) — своё venv
	python3 -m venv "$A/venv"
	"$A/venv/bin/python" -m pip install --quiet --disable-pip-version-check meson==1.6.1 ninja==1.11.1.3
	cat > "$A/bin/meson" <<'EOF'
#!/bin/sh
exec "$(dirname "$0")/../venv/bin/meson" "$@"
EOF
	cat > "$A/bin/ninja" <<'EOF'
#!/bin/sh
exec "$(dirname "$0")/../venv/bin/ninja" "$@"
EOF
else
	echo "нет ни uvx, ни python3 с venv: нечем поставить meson и ninja" >&2
	exit 1
fi
chmod +x "$A/bin/meson" "$A/bin/ninja"
export PATH=$A/bin:$PATH
command -v pkg-config > /dev/null || { echo "нет pkg-config" >&2; exit 1; }

# Флаги архитектуры и SDK — в переменных окружения (autotools/meson) и в cmake_lib (CMake)
export CC="clang -arch $ARCH -isysroot $SDK $MINFLAG"
export CXX="clang++ -arch $ARCH -isysroot $SDK $MINFLAG"
export AR=$(xcrun --find ar) RANLIB=$(xcrun --find ranlib) STRIP=$(xcrun --find strip) NM=$(xcrun --find nm)
export CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC" CPPFLAGS="-I$P/include" LDFLAGS="-L$P/lib"
export PKG_CONFIG_LIBDIR=$P/lib/pkgconfig:$P/share/pkgconfig
unset PKG_CONFIG_PATH
# autotools' config.sub (в том числе старый, из tarball'ов) знает aarch64, но не arm64
case "$ARCH" in
arm64) AUTOMACH=aarch64 ;;
*) AUTOMACH=$ARCH ;;
esac
HOSTTRIPLE=$AUTOMACH-apple-darwin

fetch() {
	local f=$SRC/${3:-$(basename "$1")}
	if [ ! -f "$f.ok" ]; then
		curl -sSfL --retry 5 -o "$f" "$1"
		echo "$2  $f" | shasum -a 256 -c --quiet -
		tar -C "$SRC" -xf "$f"
		touch "$f.ok"
	fi
}

licenses() {
	mkdir -p "$P/licenses/$2"
	find "$1" -maxdepth 2 -type f \( -iname 'COPYING*' -o -iname 'LICENSE*' -o -iname 'LICENCE*' -o -name 'FTL.TXT' \) \
		-exec cp {} "$P/licenses/$2/" \;
}

autotools() {
	local name=$1 src=$2
	shift 2
	local b=$A/deps-build/$name
	rm -rf "$b" && mkdir -p "$b"
	(cd "$b" && "$src/configure" --host=$HOSTTRIPLE --prefix="$P" --disable-shared --enable-static --with-pic "$@" \
		&& make -j"$JOBS" && make install)
}

cross_file() {
	case "$ARCH" in
	arm64) CPUFAM=aarch64 ;;
	*) CPUFAM=$ARCH ;;
	esac
	cat > "$A/deps-build/meson-cross.ini" <<EOF
[binaries]
c = ['clang', '-arch', '$ARCH', '-isysroot', '$SDK', '$MINFLAG']
cpp = ['clang++', '-arch', '$ARCH', '-isysroot', '$SDK', '$MINFLAG']
ar = '$AR'
strip = '$STRIP'
# Библиотеки статические — с их зависимостями (Libs.private): иначе программы-утилиты не компонуются
pkg-config = ['pkg-config', '--static']

[built-in options]
# freetype2 кладёт заголовки в include/freetype2 — meson'ов get_define-тест cairo их иначе не видит
c_args = ['-fPIC', '-I$P/include', '-I$P/include/freetype2']
cpp_args = ['-fPIC', '-I$P/include', '-I$P/include/freetype2']
c_link_args = ['-L$P/lib', '-arch', '$ARCH', '-isysroot', '$SDK', '$MINFLAG']
cpp_link_args = ['-L$P/lib', '-arch', '$ARCH', '-isysroot', '$SDK', '$MINFLAG']

[properties]
# sys_root не указываем: meson приставил бы его к абсолютным -I из pkg-config
# (получалось ...sdk/Users/runner/.../pixman-1); пути и так ведут в наш sysroot
pkg_config_libdir = '$P/lib/pkgconfig'

[host_machine]
system = 'darwin'
cpu_family = '$CPUFAM'
cpu = '$ARCH'
endian = 'little'
EOF
}

meson_lib() {
	local name=$1 src=$2
	shift 2
	local b=$A/deps-build/$name
	rm -rf "$b"
	meson setup "$b" "$src" --cross-file "$A/deps-build/meson-cross.ini" --prefix="$P" --libdir=lib \
		--buildtype=release -Ddefault_library=static "$@"
	ninja -C "$b" install
}

cmake_lib() {
	local name=$1 src=$2
	shift 2
	local b=$A/deps-build/$name
	rm -rf "$b" && mkdir -p "$b"
	cmake -S "$src" -B "$b" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
		-DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN" -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_INSTALL_LIBDIR=lib \
		-DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_PREFIX_PATH="$P" -DCMAKE_FIND_ROOT_PATH="$P" "$@"
	cmake --build "$b" -j"$JOBS" && cmake --install "$b"
}

step() {
	local stamp
	stamp="$P/.done-$1-$(declare -f "lib_$1" | shasum -a 256 | cut -c1-12)"
	[ -f "$stamp" ] && return
	echo "== $SDKNAME/$ARCH: $1"
	rm -f "$P/.done-$1" "$P/.done-$1"-*
	"lib_$1"
	touch "$stamp"
}

lib_zlib() {
	# zlib есть в SDK iOS (libz.tbd) — нужен только файл pkg-config
	printf 'Name: zlib\nDescription: zlib (iOS SDK)\nVersion: 1.2.13\nLibs: -lz\nCflags:\n' > "$P/lib/pkgconfig/zlib.pc"
}

lib_libpng() {
	fetch https://download.sourceforge.net/libpng/libpng-1.6.59.tar.xz d80dd2a38a37f803cb9b6ac7b14bd6e74ddc3b654780a8380bdf93523fdb4389
	autotools libpng "$SRC/libpng-1.6.59" --enable-hardware-optimizations=no
	licenses "$SRC/libpng-1.6.59" libpng
}

lib_freetype() {
	fetch https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5
	# FreeType 2.15 на Apple-платформах сам подключает модуль шрифтов Apple HVF (hvf/Scaler.h в SDK
	# iOS 18.4+/macOS 15.4+): libhvf.dylib есть только там, на iOS 14–18.3 dyld уронил бы приложение
	# при запуске. Опции --without-hvf нет — подменяем кэшированный результат проверки заголовка
	CC_BUILD=cc autotools freetype "$SRC/freetype-2.15.0" ac_cv_header_hvf_Scaler_h=no \
		--with-zlib=yes --with-png=yes --with-harfbuzz=no --with-bzip2=no --with-brotli=no
	licenses "$SRC/freetype-2.15.0" freetype
}

lib_expat() {
	fetch https://github.com/libexpat/libexpat/releases/download/R_2_9_0/expat-2.9.0.tar.xz 1e6371862cc31999b368c3b89b49994f0677e1bab5f1b2b85ae3741f5d803051
	autotools expat "$SRC/expat-2.9.0" --without-docbook --without-examples --without-tests
	licenses "$SRC/expat-2.9.0" expat
}

lib_fontconfig() {
	fetch https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz 63a0658d0e06e0fa886106452b58ef04f21f58202ea02a94c39de0d3335d7c0e
	# test/ не собирается под SDK iOS (clang 16+ строже к старому C-коду), а нам нужны только
	# библиотеки. Порядок SUBDIRS берём из сгенерированного Makefile (зависимости: src раньше
	# fc-cache и прочих утилит), убираем test/doc и перебиваем список с командной строки make
	local b=$A/deps-build/fontconfig
	rm -rf "$b" && mkdir -p "$b"
	(cd "$b" && "$SRC/fontconfig-2.15.0/configure" --host=$HOSTTRIPLE --prefix="$P" \
		--disable-shared --enable-static --with-pic --disable-docs --disable-cache-build --disable-nls \
		&& subs=$(awk '/^SUBDIRS = /{s=$0; while(s ~ /\\$/){s=substr(s,1,length(s)-1); if((getline n)>0) s=s" "n; else break} sub(/^SUBDIRS = /,"",s); print s; exit}' Makefile) \
		&& app=$(sed -n 's/^am__append_1 = //p' Makefile) \
		&& subs=${subs/\$(am__append_1)/$app} \
		&& out= \
		&& for t in $subs; do
			if [ "$t" = test ] || [ "$t" = doc ]; then continue; fi
			out="$out $t"
		done \
		&& make -j"$JOBS" SUBDIRS="$out" && make install SUBDIRS="$out")
	licenses "$SRC/fontconfig-2.15.0" fontconfig
}

lib_pixman() {
	fetch https://cairographics.org/releases/pixman-0.44.2.tar.gz 6349061ce1a338ab6952b92194d1b0377472244208d47ff25bef86fc71973466
	meson_lib pixman "$SRC/pixman-0.44.2" -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled \
		-Dopenmp=disabled -Darm-simd=disabled -Dneon=disabled -Da64-neon=disabled
	licenses "$SRC/pixman-0.44.2" pixman
}

lib_cairo() {
	fetch https://cairographics.org/releases/cairo-1.18.6.tar.xz 1c767308174337a74694da0f3ec069c271452163a1ef4540964c50c301f157d4
	meson_lib cairo "$SRC/cairo-1.18.6" -Dxlib=disabled -Dxcb=disabled -Dquartz=disabled -Dglib=disabled \
		-Dtests=disabled -Dspectre=disabled -Dsymbol-lookup=disabled -Dgtk_doc=false \
		-Dfreetype=enabled -Dfontconfig=enabled -Dpng=enabled -Dzlib=enabled
	licenses "$SRC/cairo-1.18.6" cairo
}

lib_sdl2() {
	# Только статическая библиотека: настоящий main() — в port/src/platform/ios.mm,
	# он вызывает SDL_UIKit_RunApp(SDL_main), поэтому libSDL2main не нужна.
	fetch https://github.com/libsdl-org/SDL/releases/download/release-2.30.10/SDL2-2.30.10.tar.gz f59adf36a0fcf4c94198e7d3d776c1b3824211ab7aeebeb31fe19836661196aa
	cmake_lib sdl2 "$SRC/SDL2-2.30.10" -DSDL_STATIC=ON -DSDL_SHARED=OFF -DSDL_TEST=OFF
	licenses "$SRC/SDL2-2.30.10" sdl2
}

lib_openal() {
	fetch https://openal-soft.org/openal-releases/openal-soft-1.24.1.tar.bz2 0b9883d2e372d4ce66d37b142ab10b606a8a0ed3e873d1e070b1c878b695425a
	# Порт перехватывает восемь функций OpenAL (port/src/audio/openal.cpp). На web это --wrap,
	# на iOS настоящие функции переименовываются в __real_* прямо при сборке OpenAL Soft.
	# Библиотека с 1.23 написана на C++ — определения нужны и в CXXFLAGS. alBufferDataStatic
	# переименовывается тоже: под этим именем игра держит указатель на функцию (SharedALBuffer.cpp).
	local ren="-DalGetProcAddress=__real_alGetProcAddress -DalcOpenDevice=__real_alcOpenDevice"
	ren="$ren -DalGenSources=__real_alGenSources -DalSourcePlay=__real_alSourcePlay"
	ren="$ren -DalDeleteSources=__real_alDeleteSources -DalcDestroyContext=__real_alcDestroyContext"
	ren="$ren -DalcCloseDevice=__real_alcCloseDevice -DalcCreateContext=__real_alcCreateContext"
	ren="$ren -DalBufferDataStatic=__real_alBufferDataStatic"
	cmake_lib openal "$SRC/openal-soft-1.24.1" -DLIBTYPE=STATIC -DALSOFT_EXAMPLES=OFF -DALSOFT_UTILS=OFF \
		-DALSOFT_INSTALL_EXAMPLES=OFF -DALSOFT_INSTALL_UTILS=OFF -DALSOFT_BACKEND_OBOE=OFF \
		"-DCMAKE_C_FLAGS=$CFLAGS $ren" "-DCMAKE_CXX_FLAGS=$CXXFLAGS $ren"
	# libatomic в SDK iOS нет, а OpenAL вписывает его в Libs.private, когда тестовая сборка
	# с -latomic проходит — при STATIC_LIBRARY-try_compile линковки в тесте нет
	sed -i '' 's/[[:space:]]*-latomic//' "$P/lib/pkgconfig/openal.pc"
	licenses "$SRC/openal-soft-1.24.1" openal
}

lib_openssl() {
	fetch https://github.com/openssl/openssl/releases/download/openssl-3.5.9/openssl-3.5.9.tar.gz 603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
	rm -rf "$A/deps-build/openssl" && cp -a "$SRC/openssl-3.5.9" "$A/deps-build/openssl"
	(cd "$A/deps-build/openssl" && env -u CC -u CXX -u AR -u RANLIB -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
		./Configure "$OSTARGET" no-shared no-tests no-apps no-docs no-module no-legacy \
		"$MINFLAG" \
		--prefix="$P" --libdir=lib --openssldir=/nonexistent/medecomp-openssl \
		&& make -j"$JOBS" build_libs && make install_dev)
	licenses "$SRC/openssl-3.5.9" openssl
}

lib_curl() {
	fetch https://curl.se/download/curl-8.23.0.tar.xz 8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5
	cmake_lib curl "$SRC/curl-8.23.0" -DBUILD_STATIC_LIBS=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_CURL_EXE=OFF \
		-DBUILD_TESTING=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF \
		-DCURL_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$P" -DOPENSSL_USE_STATIC_LIBS=ON -DCMAKE_FIND_ROOT_PATH="$P" \
		-DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_USE_LIBPSL=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF \
		-DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBSSH2=OFF -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON
	licenses "$SRC/curl-8.23.0" curl
}

lib_qrencode() {
	fetch https://github.com/fukuchi/libqrencode/archive/refs/tags/v4.1.1.tar.gz 5385bc1b8c2f20f3b91d258bf8ccc8cf62023935df2d2676b5b67049f31a049c libqrencode-4.1.1.tar.gz
	cmake_lib qrencode "$SRC/libqrencode-4.1.1" -DWITH_TOOLS=NO -DBUILD_SHARED_LIBS=NO -DCMAKE_POLICY_VERSION_MINIMUM=3.5
	licenses "$SRC/libqrencode-4.1.1" qrencode
}

lib_fonts() {
	# Шрифты лаунчера (кириллица/латиница); внутриигровые шрифты — в копии игры пользователя
	fetch https://github.com/liberationfonts/liberation-fonts/files/7261482/liberation-fonts-ttf-2.1.5.tar.gz 7191c669bf38899f73a2094ed00f7b800553364f90e2637010a69c0e268f25d0
	mkdir -p "$P/share/fonts"
	cp "$SRC"/liberation-fonts-ttf-2.1.5/LiberationSans-*.ttf "$P/share/fonts/"
	cp "$SRC"/liberation-fonts-ttf-2.1.5/LICENSE "$P/share/fonts/"
}

lib_cacert() {
	# Слепок корневых сертификатов Mozilla (curl.se/ca/cacert.pem, 2026-12-31,
	# sha256 e356a5219f234da64b8589947e3a6f1ed9fc0906358c8d354d804bf3c0ff2f12), MPL-2.0 —
	# лежит в репозитории (ios/cacert.pem): системное хранилище сертификатов iOS недоступно
	mkdir -p "$P/share"
	cp "$ROOT/ios/cacert.pem" "$P/cacert.pem"
}

host_gperf() {
	# fontconfig просит gperf; на runner'ах его может не быть — собираем в build/ios/host
	[ -x "$A/host/bin/gperf" ] && return
	command -v gperf > /dev/null && return
	fetch https://ftp.gnu.org/pub/gnu/gperf/gperf-3.1.tar.gz 588546b945bba4b70b6a3a616e80b4ab466e3f33024a352fc2198112cdbb3ae2
	(cd "$SRC/gperf-3.1" && env -u CC -u CXX -u AR -u RANLIB -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS \
		CXX="c++" CXXFLAGS="-O2 -std=gnu++11" ./configure --prefix="$A/host" \
		> /dev/null && make -j"$JOBS" > /dev/null && make install > /dev/null)
}

host_gperf
export PATH=$A/host/bin:$PATH
cross_file
for lib in zlib libpng freetype expat fontconfig pixman cairo sdl2 openal openssl curl qrencode fonts cacert; do
	step $lib
done
echo "готово: $P"
