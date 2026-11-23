#!/bin/bash

. $LKP_SRC/lib/debug.sh
. $LKP_SRC/lib/install.sh
. $LKP_SRC/lib/reproduce-log.sh

# shellcheck disable=SC2120
get_benchmark_path()
{
	local pkgdir=${1:-$pkgdir}
	local pkgname=${2:-$pkgname}

	# pkgdir is like /tmp/lkp/dbench/pkg/dbench
	echo "${pkgdir}/lkp/benchmarks/${pkgname}"
}

prepare_benchmark_path()
{
	export benchmark_path=$(get_benchmark_path)
}

get_src_pkg_dir()
{
	local pkgname=${1:-$pkgname}
	local srcdir=${2:-$srcdir}

	# srcdir is like /tmp/lkp/dbench/src
	echo "${srcdir}/${pkgname}"
}

cd_src_pkg_dir()
{
	local src_pkg_dir=$(get_src_pkg_dir $1)

	log_cmd cd $src_pkg_dir
}

rename_versioned_src_pkg_dir()
{
	local versioned_pkgname=${1:-$pkgname-$pkgver}

	log_cmd mv "$srcdir/$versioned_pkgname" "$srcdir/$pkgname"
}

split_args()
{
	local args_before_dash=$1
	local args_after_dash=$2
	shift 2

	local target_args=$args_before_dash
	local quoted_arg

	for arg in "$@"; do
		if [[ "$arg" == "--" ]]; then
			target_args=$args_after_dash
			continue
		fi

		printf -v quoted_arg %q "$arg"
		eval "${target_args}+=($quoted_arg)"
	done
}

generate_configure()
{
	[[ -x "configure" ]] && return
	[[ -x "autogen.sh" ]] && return
	[[ -f "configure.ac" ]] || return 0

	log_cmd libtoolize --force --copy || true
	log_cmd aclocal
	log_cmd autoheader
	log_cmd automake --add-missing --copy
	log_cmd autoconf
}

# Args: everything before '--' goes to configure, everything after to make
# shellcheck disable=SC2120
make_src_pkg()
{
	local configure_args=()
	local make_args=()

	split_args configure_args make_args "$@"

	cd_src_pkg_dir

	generate_configure

	[[ -x "autogen.sh" ]] && ./autogen.sh
	[[ -x "configure" ]] && ./configure "${configure_args[@]}"

	make -j"$(nproc)" "${make_args[@]}"
}

make_install_src_pkg()
{
	cd_src_pkg_dir

	make install "$@"
}

meson_src_pkg()
{
	local setup_args=()
	local configure_args=()

	split_args setup_args configure_args "$@"

	cd_src_pkg_dir

	if [[ ! -d "build" ]]; then
		log_cmd meson setup build --prefix="$benchmark_path" "${setup_args[@]}"
	fi

	if [[ ${#configure_args[@]} -gt 0 ]]; then
		log_cmd meson configure "${configure_args[@]}" build
	fi

	log_cmd meson compile -C build
}

meson_install_src_pkg()
{
	cd_src_pkg_dir
	log_cmd meson install -C build "$@"
}

pip3_install()
{
	local package=$1

	local options
	pip3 install -h | grep -q break-system-packages && options="--break-system-packages"

	pip3 install $options $package
}

build_pahole()
{
	cd_src_pkg_dir pahole

	mkdir build
	cd build || return
	log_cmd cmake -D__LIB=lib -DCMAKE_INSTALL_PREFIX=$pkgdir/usr ..
	log_cmd make install
}

build_dropwatch()
{
	cd_src_pkg_dir dropwatch

	# when use latest 1.5.4 in Debian 10, compile error:
	# configure: error: libreadline is required
	# ==> ERROR: A failure occurred in build().
	#    Aborting...
	# so, keeps 1.5.3 in Debian 10/Debian 11.
	local distro=$(basename $rootfs)
	if [[ "$distro" == *"debian-12"* ]]; then
		git checkout v1.5.4
	else
		git checkout v1.5.3
	fi

	./autogen.sh
	./configure --prefix=$benchmark_path/$pkgname/dropwatch
	make 2>&1
	make install
}

build_iproute2()
{
	cd_src_pkg_dir iproute2-next

	./configure
	make 2>&1
	DESTDIR=$benchmark_path/$pkgname/iproute2-next make install
}

build_edk2()
{
	cd_src_pkg_dir edk2

	source edksetup.sh BaseTools

	git submodule update --init --recursive

	log_cmd make -C BaseTools/Source/C 2>&1

	# generate Build/OvmfX64/DEBUG_GCC*/FV/OVMF.fd
	log_cmd OvmfPkg/build.sh -a X64 -n 112
}

pack_edk2()
{
	pack_contents "$srcdir"/edk2/Build/OvmfX64/DEBUG_GCC*/FV/OVMF.fd "${pkgdir}/lkp/benchmarks/edk2/Build/OvmfX64/DEBUG_GCC/FV"
}

pack_avocado_vt()
{
	local avocado_data_dir=$1
	local avocado_conf_file=/etc/avocado/avocado.conf

	# avocado still does "import pkg_resources" in its own code, but that
	# module was removed from setuptools entirely in setuptools 82.0.0.
	# avocado-framework's own dependency on setuptools is unpinned, so an
	# unconstrained pip3_install below would otherwise pull in the latest
	# (pkg_resources-less) setuptools and break the "avocado" entrypoint
	# with "ModuleNotFoundError: No module named 'pkg_resources'". Pre-install
	# the last version that still ships it so that requirement is already
	# satisfied and pip leaves it alone.
	pip3_install "setuptools<82"
	pip3_install avocado-framework
	pip3_install git+https://github.com/avocado-framework/avocado-vt

	log_cmd mkdir -p "$(dirname $avocado_conf_file)"
	log_cmd mkdir -p "$avocado_data_dir"

	cat <<EOT >$avocado_conf_file
[datadir.paths]
data_dir = $avocado_data_dir
EOT

	log_cmd avocado vt-bootstrap --yes-to-all --vt-type qemu

	# reduce package size
	rm -rf $avocado_data_dir/avocado-vt/images/*
	find $avocado_data_dir/avocado-vt/virttest/test-providers.d -depth -name .git -type d -exec rm -rf {} +

	pack_contents "$avocado_conf_file"
	pack_contents "$avocado_data_dir"

	# packages location
	#   debian: /usr/lib/python3/dist-packages/ and /usr/local/lib/python3.x/dist-packages/
	#   centos: /usr/lib/python3.x/site-packages/ and /usr/local/lib/python3.x/site-packages/
	pack_contents /usr/lib/python3*

	# /usr/local/lib/python3.11/dist-packages# ls -d avocado*
	# avocado  avocado_framework-107.0.egg-info  avocado_framework_plugin_vt-104.0.dist-info  avocado_vt
	#
	# # find / -name pytest
	# /usr/local/bin/pytest
	# /usr/local/lib/python3.9/site-packages/pytest
	pack_contents /usr/local
}

# pack_contents /usr/lib/python3
# pack_contents "$srcdir/lkvs/KVM" "${pkgdir}/lkp/benchmarks/lkvs"
pack_contents()
{
	if [[ "$#" == 0 ]]; then
		echo "${FUNCNAME[0]}: miss argument" 1>&2
		return 1
	elif [[ "$#" == 1 ]]; then
		local src="$1"
		[[ $src ]] || return

		pack_contents "$src" "$pkgdir/$(dirname $src)"
	else
		# last argument is dst_dir
		mkdir -p "${!#}"

		log_cmd cp -a "$@"
	fi
}

# shellcheck disable=SC2120
pack_src_pkg_contents()
{
	local dst_dir=${DESTDIR:-$benchmark_path}
	local src_pkg_dir=$(get_src_pkg_dir)

	if [[ "$#" == 0 ]]; then
		pack_contents "$src_pkg_dir/." "$dst_dir"
	else
		(
			cd "$src_pkg_dir" || exit

			# shellcheck disable=SC2068 # intentional: expand a caller's
			# glob string (e.g. "phpbench-0.8.1-patched2/*") here, after
			# the cd above, not at the PKGBUILD call site.
			pack_contents $@ "$dst_dir"
		)
	fi
}

pack_src_pkg_execs()
{
	local exec_prefix=$1

	mkdir -p $benchmark_path

	(
		cd "$(get_src_pkg_dir)" || exit

		if [[ "$exec_prefix" ]]; then
			find . -maxdepth 1 -type f -executable -name "${exec_prefix}*" -exec cp -a {} $benchmark_path \;
		else
			find . -maxdepth 1 -type f -executable ! -name ".*" -exec cp -a {} $benchmark_path \;
		fi
	)
}

update_submodules()
{
	git submodule update --init --recursive
}

pkgbuild_build_qemu()
{
	local qemu_branch=$1
	local qemu_commit=$2
	local qemu_config=x86_64-softmmu

	[[ -n "$qemu_commit" ]] || return
	[[ -n "$qemu_branch" ]] || return

	local qemu_remote=${qemu_branch%%/*}

	cd_src_pkg_dir $qemu_remote

	log_cmd git checkout -q $qemu_commit

	update_submodules

	log_cmd ./configure --target-list="$qemu_config" --disable-docs --enable-kvm --prefix=${pkgdir}/usr

	unset LDFLAGS
	log_cmd make -j $nr_cpu 2>&1
}

pack_qemu()
{
	local qemu_branch=$1
	[[ -n "$qemu_branch" ]] || return

	local qemu_remote=${qemu_branch%%/*}

	cd_src_pkg_dir $qemu_remote

	log_cmd make install V=1

	# create /bin/kvm link that app like avocado list requires kvm bin
	log_cmd ln -s qemu-system-x86_64 $pkgdir/usr/bin/kvm
}

pack_to_cgz()
{
	local output="$1"
	shift
	cpio -o -H newc --quiet "$@" | gzip -n -9 >"$output"
	local status=("${PIPESTATUS[@]}")

	# cpio/gzip can both exit 0 while producing an empty archive, e.g.
	# when cpio itself is missing from the packaging rootfs -- gzip still
	# "succeeds" compressing the zero bytes it receives on stdin.
	[[ ${status[0]} -eq 0 && ${status[1]} -eq 0 ]] || {
		echo "pack_to_cgz: failed packing $output (cpio=${status[0]} gzip=${status[1]})" >&2
		return 1
	}
}

# Usage:
#   build_install_valgrind_pmem [install_prefix]
#
build_install_valgrind_pmem()
{
	local prefix=${1:-/usr/local}

	cd_src_pkg_dir valgrind

	git submodule update --init --recursive

	./autogen.sh
	./configure --prefix=$prefix CFLAGS="-fno-stack-protector"
	make -j"$(nproc)"
	make install
}

# Usage:
#   build_install_libcxx [install_path]
#
build_install_libcxx()
{
	local install_path=${1:-/usr/local/libcxx}

	cd_src_pkg_dir libcxxabi
	git checkout release_39

	cd_src_pkg_dir llvm
	git checkout release_39

	cd_src_pkg_dir libcxx
	git checkout release_39

	export CC=clang
	export CXX=clang++

	local cmake_cmd=cmake
	if [[ "$DISTRO" == "centos" || "$DISTRO" == "aliyun" ]]; then
		cmake_cmd=cmake3
	fi

	cp -af "${srcdir}/libcxxabi" "${srcdir}/llvm/projects"
	cp -af "${srcdir}/libcxx" "${srcdir}/llvm/projects"

	mkdir -p "${srcdir}/build/abi"
	mkdir -p "${srcdir}/build/lib"

	cd_src_pkg_dir build/abi
	$cmake_cmd -DLLVM_PATH="${srcdir}/llvm" \
		-DCMAKE_INSTALL_PREFIX="${install_path}" \
		"${srcdir}/llvm/projects/libcxxabi/"
	make -j"$(nproc)"
	make install

	# xlocale.h was removed since libc6-dev 2.26
	if [[ ! -f /usr/include/xlocale.h ]]; then
		touch "${srcdir}/llvm/projects/libcxx/include/xlocale.h"
	fi

	cd_src_pkg_dir build/lib
	$cmake_cmd -DLLVM_PATH="${srcdir}/llvm" \
		-DLIBCXX_CXX_ABI=libcxxabi \
		-DLIBCXX_CXX_ABI_INCLUDE_PATHS="${srcdir}/llvm/projects/libcxxabi/include" \
		-DCMAKE_INSTALL_PREFIX="${install_path}" \
		-DLIBCXX_CXX_ABI_LIBRARY_PATH="${install_path}/lib" \
		"${srcdir}/llvm/projects/libcxx"
	make -j"$(nproc)"
	make install
}

prepare()
{
	prepare_benchmark_path
}

build()
{
	make_src_pkg
}

package()
{
	pack_src_pkg_contents
}

build_util_linux()
{
	cd_src_pkg_dir util-linux

	./autogen.sh
	./configure
	make
}

get_kernel_version()
{
	# format: X.Y.Z-...
	local version=$(uname -r)
	# format: X.Y.Z
	local a=${version%%-*}
	# format: X.Y
	local b=${a%.*}
	echo "v$b"
}

build_kernel_selftests_tools()
{
	cd_src_pkg_dir linux

	[[ "$LKP_LOCAL_RUN" == "1" ]] && {
		if [[ -d .git ]]; then
			local installed_version="$(get_kernel_version)"
			git tag | grep -x "${installed_version}" || die "can not bring the download kernel version into correspondence with the installed kernel"

			echo "switch to version $installed_version ..."
			git checkout -b "test-${installed_version}" "$installed_version"
		else
			echo "please make sure the version of current kernel is $installed_version"
		fi
	}

	make allyesconfig
	make prepare
	# build cpupower
	cd tools/power/cpupower || return
	make
}

# Kernel-source-relative paths needed to build kselftests but not
# reachable by walking tools/testing/selftests/** for symlinks (see
# selftests_symlink_target_dirs() below). Shared by
# install_kernel_selftests() and other scripts that source this file
# to build a kselftests initrd.
selftests_static_target_dirs()
{
	echo arch/arm64/tools
	echo arch/x86
	echo Documentation/netlink
	echo drivers/iommu/iommufd/iommufd_test.h
	echo include
	echo kernel/bpf
	echo lib
	echo Makefile
	echo mm/gup_test.h
	echo samples
	echo scripts
	echo tools
}

# Resolve tools/testing/selftests/** symlinks pointing outside tools/
# (e.g. vfio's DSA/IOAT helpers into drivers/dma/), and print target
# directories not already covered by selftests_static_target_dirs().
# Must be run with $PWD at the kernel source root.
selftests_symlink_target_dirs()
{
	local -a covered
	read -r -a covered <<<"tools/testing/selftests $(selftests_static_target_dirs)"

	local link target rel dir excl is_covered
	while IFS= read -r link; do
		target=$(readlink -f "$link") || continue
		rel=${target#"$PWD"/}
		[[ $rel != "$target" ]] || continue # resolves outside the source tree

		dir=$(dirname "$rel")
		is_covered=
		for excl in "${covered[@]}"; do
			[[ $dir == "$excl" || $dir == "$excl"/* ]] || continue
			is_covered=1
			break
		done
		[[ $is_covered ]] || echo "$dir"
	done < <(find tools/testing/selftests -type l 2>/dev/null) | sort -u
}

install_kernel_selftests()
{
	cd_src_pkg_dir linux

	local header_dir="/tmp/linux-headers"

	mkdir -p "${header_dir}"
	make headers_install INSTALL_HDR_PATH="${header_dir}"

	pack_contents "${header_dir}/include" "${benchmark_path}/usr"
	pack_contents "${header_dir}/include/asm" "${benchmark_path}/tools/include/uapi"

	local dir
	for dir in $(selftests_static_target_dirs) $(selftests_symlink_target_dirs); do
		pack_contents $dir "$(dirname "${benchmark_path}/$dir")"
	done

	# Pack any missing symlink targets referenced from tools/
	local link target rel_target
	while IFS= read -r -d '' link; do
		target=$(realpath "$link" 2>/dev/null || true)
		if [[ -n "$target" && -e "$target" && "$target" == "$PWD/"* ]]; then
			rel_target="${target#$PWD/}"
			if [[ ! -e "${benchmark_path}/$rel_target" ]]; then
				pack_contents "$rel_target" "$(dirname "${benchmark_path}/$rel_target")"
			fi
		fi
	done < <(find tools -type l -print0)
}
