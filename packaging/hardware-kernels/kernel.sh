# shellcheck shell=bash disable=SC2034,SC2154
# The build of Simurvan's hardware kernels (ADR 0068 decision 4):
# linux-t2 (packaging/linux-t2) and linux-surface (packaging/linux-surface),
# sourced by both recipes so the two are built the one same way.
#
# Each is Arch's own `linux` of the release its recipe names
# (`_arch_linux`, Arch's kernel source tag and its config), with one
# upstream patch set on top, pinned to one commit (`_patchset_commit`):
# t2linux's for the T2 Macs, linux-surface's for the Surfaces. Every source
# is a file at a fixed address checked by its SHA-256 in the recipe: the
# kernel.org tarball (and its PGP signature, by Linus Torvalds' or Greg
# Kroah-Hartman's key), Arch's patch for that release (and its signature,
# by Jan Alexander Steffens' key), Arch's config.x86_64 at the release's
# tag of gitlab.archlinux.org/archlinux/packaging/packages/linux, and each
# file of the patch set at the pinned commit, never a branch. Machines never
# read an upstream repository: CI builds these into [simurvan] (signed with
# the repository key, mirrored on Codeberg, ADR 0020).
#
# The steps are Arch's for linux 7.3.6.arch1-1 (0BSD, Jan Alexander Steffens;
# gitlab.archlinux.org/archlinux/packaging/packages/linux at that tag), with
# three differences, each for a reason:
#
# * The patch set's patches are applied after Arch's, in the order the
#   recipe lists them (`_patches`), each with `--fuzz=0`: a hunk that does
#   not apply exactly stops the build rather than land somewhere close.
# * The patch set's config fragment is merged into Arch's config, and every
#   option it sets must hold after `make olddefconfig`: an option Kconfig
#   dropped (a dependency the patch set did not bring) is named and stops
#   the build, unless the recipe lists it in `_unenforced` with why. An
#   option silently lost is exactly how a machine ends up without its
#   keyboard driver.
# * No docs package (`-docs`): no machine reads it, and it doubles the
#   build.
#
# The kernel release is `<version>-<pkgrel>-<name>` (7.3.6-arch1-1-t2): the
# modules go to their own /usr/lib/modules directory, beside the stock
# linux's, and mkinitcpio's hook names the boot files after `pkgbase`
# (/boot/vmlinuz-linux-t2, /boot/initramfs-linux-t2.img).
#
# What a recipe sets before sourcing this file: pkgbase, pkgname (the
# kernel and its -headers, written out so a reader of the recipe alone
# sees them), pkgver, pkgrel,
# pkgdesc, _arch_linux (Arch's pkgver-pkgrel this kernel is built on),
# _patchset (its name in words), _patchset_url, _patchset_commit, _patches
# (the patch set's patch files, in order, as their local source names),
# _fragment (the patch set's config fragment, as its local source name),
# _unenforced (fragment options allowed not to hold, each `CONFIG_X: why`),
# source and sha256sums for everything.

_srcname=linux-${pkgver%.*}
_srctag=v${pkgver%.*}-${pkgver##*.}
url="https://github.com/archlinux/linux"
arch=(x86_64)
license=(GPL-2.0-only)
# Arch's, without the documentation's (no -docs package).
makedepends=(
	bc
	binutils
	cpio
	gettext
	glibc
	libelf
	libgcc
	openssl
	pahole
	perl
	python
	rust
	rust-bindgen
	rust-src
	tar
	xxhash
	xz
	zlib
	zstd
)
options=(!debug !strip)
validpgpkeys=(
	ABAF11C65A2970B130ABE3C479BE3E4300411886 # Linus Torvalds
	647F28654894E3BD457199BE38DBBDC86092693E # Greg Kroah-Hartman
	83BC8889351B5DEBBB68416EB8AC08600F108CDF # Jan Alexander Steffens (heftig)
)
# The sources every hardware kernel shares: the kernel, Arch's patch for
# the release, Arch's config at the release's tag.
_hk_sources=(
	"https://cdn.kernel.org/pub/linux/kernel/v${pkgver%%.*}.x/${_srcname}.tar.xz"
	"https://cdn.kernel.org/pub/linux/kernel/v${pkgver%%.*}.x/${_srcname}.tar.sign"
	"https://github.com/archlinux/linux/releases/download/${_srctag}/linux-${_srctag}.patch.zst"
	"https://github.com/archlinux/linux/releases/download/${_srctag}/linux-${_srctag}.patch.zst.sig"
	"arch-config.x86_64::https://gitlab.archlinux.org/archlinux/packaging/packages/linux/-/raw/${_arch_linux}/config.x86_64"
)

export KBUILD_BUILD_HOST=simurvan
export KBUILD_BUILD_USER=$pkgbase
KBUILD_BUILD_TIMESTAMP="$(date -Ru${SOURCE_DATE_EPOCH:+d @$SOURCE_DATE_EPOCH})"
export KBUILD_BUILD_TIMESTAMP

# The options a config fragment sets, one `CONFIG_X=value` per line, a
# `# CONFIG_X is not set` line as `CONFIG_X=n`.
_hk_fragment_options() { # _hk_fragment_options FILE
	sed -n -e 's/^\(CONFIG_[A-Za-z0-9_]*\)=\(.*\)$/\1=\2/p' \
		-e 's/^# \(CONFIG_[A-Za-z0-9_]*\) is not set$/\1=n/p' -- "$1"
}

# What `.config` says of one option, in the same form (`n` when unset).
_hk_config_value() { # _hk_config_value CONFIG_X
	local v
	v=$(sed -n "s/^$1=\(.*\)$/\1/p" .config)
	printf '%s' "${v:-n}"
}

_hk_prepare() {
	cd "$_srcname" || return 1

	echo "Setting version..."
	echo "-$pkgrel" >localversion.10-pkgrel
	echo "${pkgbase#linux}" >localversion.20-pkgname

	echo "Applying Arch's patch for $_srctag..."
	patch -Np1 --fuzz=0 <"../linux-${_srctag}.patch"

	local p
	for p in "${_patches[@]}"; do
		echo "Applying $_patchset $p..."
		patch -Np1 --fuzz=0 <"../$p" || {
			echo "$p from $_patchset_url at $_patchset_commit does not apply to $_srctag: the pin and the kernel do not belong together (packaging/bump-hardware-kernel.sh)" >&2
			return 1
		}
	done

	echo "Setting config..."
	cp ../arch-config.x86_64 .config
	local line key want
	while IFS= read -r line; do
		key=${line%%=*} want=${line#*=}
		case $want in
			n) scripts/config --file .config --disable "${key#CONFIG_}" ;;
			y) scripts/config --file .config --enable "${key#CONFIG_}" ;;
			m) scripts/config --file .config --module "${key#CONFIG_}" ;;
			*) scripts/config --file .config --set-val "${key#CONFIG_}" "$want" ;;
		esac
	done < <(_hk_fragment_options "../$_fragment")
	make olddefconfig
	diff -u ../arch-config.x86_64 .config || :

	# Every option the fragment sets holds now, or the recipe says why not.
	local lost=() got entry
	while IFS= read -r line; do
		key=${line%%=*} want=${line#*=}
		got=$(_hk_config_value "$key")
		[[ $got == "$want" ]] && continue
		for entry in "${_unenforced[@]}"; do
			[[ ${entry%%:*} == "$key" ]] && continue 2
		done
		lost+=("$key=$want (Kconfig left $got)")
	done < <(_hk_fragment_options "../$_fragment")
	if ((${#lost[@]})); then
		printf '%s sets options the kernel config does not keep:\n' "$_fragment" >&2
		printf '  %s\n' "${lost[@]}" >&2
		echo "find the dependency it lacks, or list the option in _unenforced with why" >&2
		return 1
	fi

	make -s kernelrelease >version
	echo "Prepared $pkgbase version $(<version)"
}

_hk_build() {
	cd "$_srcname" || return 1
	make all
	make -C tools/bpf/bpftool vmlinux.h feature-clang-bpf-co-re=1
}

_hk_package_kernel() {
	pkgdesc="The $pkgdesc kernel and modules"
	depends=(coreutils initramfs kmod)
	optdepends=(
		"$pkgbase-headers: headers and scripts for building modules"
		'linux-firmware: firmware images needed for some devices'
		'wireless-regdb: to set the correct wireless channels of your country'
	)

	cd "$_srcname" || return 1
	local modulesdir
	modulesdir="$pkgdir/usr/lib/modules/$(<version)"

	echo "Installing boot image..."
	# mkinitcpio's hook copies it to /boot/vmlinuz-$pkgbase; systemd looks
	# for it here for hibernation.
	install -Dm644 "$(make -s image_name)" "$modulesdir/vmlinuz"

	# Used by mkinitcpio to name the kernel's boot files.
	echo "$pkgbase" | install -Dm644 /dev/stdin "$modulesdir/pkgbase"

	echo "Installing modules..."
	ZSTD_CLEVEL=19 make INSTALL_MOD_PATH="$pkgdir/usr" INSTALL_MOD_STRIP=1 \
		DEPMOD=/doesnt/exist modules_install # depmod runs on the machine

	rm "$modulesdir"/build
}

_hk_package_headers() {
	pkgdesc="Headers and scripts for building modules for the $pkgdesc kernel"
	depends=(binutils glibc libelf libgcc openssl pahole xxhash zlib zstd)
	# Not LINUX-HEADERS: that names the stock kernel's headers to Arch's
	# packages, and these are for $pkgbase only.

	cd "$_srcname" || return 1
	local builddir karch=x86
	builddir="$pkgdir/usr/lib/modules/$(<version)/build"

	echo "Installing build files..."
	install -Dt "$builddir" -m644 .config Makefile Module.symvers System.map \
		localversion.* version vmlinux tools/bpf/bpftool/vmlinux.h
	install -Dt "$builddir/kernel" -m644 kernel/Makefile
	install -Dt "$builddir/arch/$karch" -m644 "arch/$karch/Makefile"
	cp -t "$builddir" -a scripts
	ln -srt "$builddir" "$builddir/scripts/gdb/vmlinux-gdb.py"

	if [[ $(scripts/config -s CONFIG_HAVE_STACK_VALIDATION) == y ]]; then
		install -Dt "$builddir/tools/objtool" tools/objtool/objtool
	fi
	if [[ $(scripts/config -s CONFIG_DEBUG_INFO_BTF_MODULES) == y ]]; then
		install -Dt "$builddir/tools/bpf/resolve_btfids" tools/bpf/resolve_btfids/resolve_btfids
	fi

	echo "Installing headers..."
	cp -t "$builddir" -a include
	cp -t "$builddir/arch/$karch" -a "arch/$karch/include"
	install -Dt "$builddir/arch/$karch/kernel" -m644 "arch/$karch/kernel/asm-offsets.s"
	install -Dt "$builddir/drivers/md" -m644 drivers/md/*.h
	install -Dt "$builddir/net/mac80211" -m644 net/mac80211/*.h
	install -Dt "$builddir/drivers/media/i2c" -m644 drivers/media/i2c/msp3400-driver.h
	install -Dt "$builddir/drivers/media/usb/dvb-usb" -m644 drivers/media/usb/dvb-usb/*.h
	install -Dt "$builddir/drivers/media/dvb-frontends" -m644 drivers/media/dvb-frontends/*.h
	install -Dt "$builddir/drivers/media/tuners" -m644 drivers/media/tuners/*.h
	install -Dt "$builddir/drivers/iio/common/hid-sensors" -m644 drivers/iio/common/hid-sensors/*.h

	echo "Installing KConfig files..."
	find . -name 'Kconfig*' -exec install -Dm644 {} "$builddir/{}" \;

	if [[ $(scripts/config -s CONFIG_RUST) == y ]]; then
		echo "Installing Rust files..."
		install -Dt "$builddir/rust" -m644 rust/*.rmeta
		install -Dt "$builddir/rust" rust/*.so
	fi

	echo "Installing unstripped VDSO..."
	make INSTALL_MOD_PATH="$pkgdir/usr" vdso_install link=

	echo "Removing unneeded architectures..."
	local a
	for a in "$builddir"/arch/*/; do
		[[ $a == */$karch/ ]] && continue
		rm -r -- "$a"
	done

	echo "Removing documentation, broken symlinks and loose objects..."
	rm -r -- "$builddir/Documentation"
	find -L "$builddir" -type l -delete
	find "$builddir" -type f -name '*.o' -delete

	echo "Stripping build tools..."
	local file
	while read -rd '' file; do
		case "$(file -Sib "$file")" in
			application/x-sharedlib\;*) strip -v "$STRIP_SHARED" "$file" ;;
			application/x-archive\;*) strip -v "$STRIP_STATIC" "$file" ;;
			application/x-executable\;*) strip -v "$STRIP_BINARIES" "$file" ;;
			application/x-pie-executable\;*) strip -v "$STRIP_SHARED" "$file" ;;
		esac
	done < <(find "$builddir" -type f -perm -u+x ! -name vmlinux -print0)
	strip -v "$STRIP_STATIC" "$builddir/vmlinux"

	mkdir -p "$pkgdir/usr/src"
	ln -sr "$builddir" "$pkgdir/usr/src/$pkgbase"
}

prepare() { _hk_prepare; }
build() { _hk_build; }
eval "package_$pkgbase() { _hk_package_kernel; }"
eval "package_$pkgbase-headers() { _hk_package_headers; }"
