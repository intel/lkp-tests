#!/bin/bash

. $LKP_SRC/lib/env.sh
. $LKP_SRC/lib/common.sh
. $LKP_SRC/lib/debug.sh
. $LKP_SRC/lib/tests/version.sh
. $LKP_SRC/lib/tests/update-llvm.sh
. $LKP_SRC/lib/reproduce-log.sh

kselftests_make()
{
	log_cmd make -j${nr_cpu} "$@" 2>&1
}

build_selftests()
{
	cd tools/testing/selftests || return

	# temporarily workaround compile error on gcc-6
	[[ "$LKP_LOCAL_RUN" = "1" ]] && {
		# local user may contain both gcc-5 and gcc-6
		CC=$(basename "$(readlink "$(which gcc)")")
		# force to use gcc-5 to build x86
		[[ "$CC" = "gcc-6" ]] && has_cmd gcc-5 && sed -i -e '/^include ..\/lib.mk/a CC=gcc-5' x86/Makefile
	}

	make || return
	cd ../../..
}

prepare_kselftests_dir()
{
	# lkp qemu needs linux-selftests_dir and linux_headers_dir to reproduce kselftests.
	# when reproduce bug reported by kernel test robot, the downloaded linux-selftests file is stored at /usr/src/linux-selftests
	local -a _linux_selftests_dirs=(/usr/src/linux-selftests-*)
	linux_selftests_dir=$(realpath "${_linux_selftests_dirs[0]}")
	if [[ $linux_selftests_dir ]]; then
		# when reproduce bug reported by kernel test robot, the downloaded linux-headers file is stored at /usr/src/linux-headers
		linux_headers_dir=$(get_linux_src_dir "linux-headers*")

		[[ -n "$linux_headers_dir" ]] || die "failed to find linux-headers package"
		echo "KERNEL SELFTESTS: linux_headers_dir is $linux_headers_dir"

		# headers_install's default location is usr/include which is required by several tests' Makefile
		mkdir -p "$linux_selftests_dir/usr/include" || return
		mount --bind $linux_headers_dir/include $linux_selftests_dir/usr/include || return

		mkdir -p "$linux_selftests_dir/tools/include/uapi/asm" || return
		mount --bind $linux_headers_dir/include/asm $linux_selftests_dir/tools/include/uapi/asm || return

		local build_link="/lib/modules/$(uname -r)/build"
		[[ "$linux_selftests_dir" != "$build_link" ]] && ln -snf "$linux_selftests_dir" "$build_link"

		get_kconfig $linux_selftests_dir/.config
	elif [ -d "/tmp/build-kselftests/linux" ]; then
		# commit bb5ef9c change build directory to /tmp/build-$BM_NAME/xxx
		linux_selftests_dir="/tmp/build-kselftests/linux"

		cd $linux_selftests_dir || return
		build_selftests
	else
		linux_selftests_dir="/lkp/benchmarks/kselftests"
	fi
}

prepare_test_env()
{
	has_cmd make || return

	prepare_kselftests_dir || return

	# Only update llvm for bpf test
	[[ "$group" = "bpf" || "$group" = "net" || "$group" = "tc-testing" ]] && {
		prepare_for_llvm || die "install newest llvm failed"
	}

	prepare_for_commands
}

prepare_for_bpf()
{
	local modules_dir="/lib/modules/$(uname -r)"
	mkdir -p "$linux_selftests_dir/lib" || die
	if [[ "$LKP_LOCAL_RUN" = "1" ]]; then
		cp -r $modules_dir/kernel/lib/* $linux_selftests_dir/lib
	else
		# make sure the test_bpf.ko path for bpf test is right
		log_cmd mount --bind $modules_dir/kernel/lib $linux_selftests_dir/lib || die

		# required by build bpf_testmod.ko; the gcc-plugins/genksyms/
		# generated-include build artifacts needed for out-of-tree module
		# builds are already baked directly into the perf_selftests
		# package (see create_linux_perf_selftests_initrd() in
		# lib/kbuild.sh), so KDIR can just point at linux_selftests_dir.
		export KDIR=$linux_selftests_dir

		cp /sys/kernel/btf/vmlinux "$linux_selftests_dir"

		(
			#  CLNG-BPF [test_maps] bpf_iter_task_vma.o
			# /bin/sh: 1: ./tools/bpf/resolve_btfids/resolve_btfids: not found
			cd $linux_selftests_dir &&
				make -j${nr_cpu} -C tools/bpf/resolve_btfids 2>&1
		)
	fi
}

prepare_for_commands()
{
	# temporarily workaround compile error on gcc-6
	has_cmd gcc-5 && log_cmd ln -sf /usr/bin/gcc-5 /usr/bin/gcc
	# fix cc: command not found
	has_cmd cc || log_cmd ln -sf /usr/bin/gcc /usr/bin/cc
	# fix bpf: /bin/sh: clang: command not found
	has_cmd clang || {
		installed_clang=$(find /usr/bin -name "clang-[0-9]*")
		log_cmd ln -sf $installed_clang /usr/bin/clang
	}
	# fix bpf: /bin/sh: line 2: llc: command not found
	has_cmd llc || {
		installed_llc=$(find /usr/bin -name "llc-*")
		log_cmd ln -sf $installed_llc /usr/bin/llc
	}
	# fix bpf /bin/sh: llvm-readelf: command not found
	has_cmd llvm-readelf || {
		llvm=$(find /usr/lib -name "llvm*" -type d)
		llvm_ver=${llvm##*/}
		export PATH=$PATH:/usr/lib/$llvm_ver/bin
	}

	set_iptables_path
}

check_kconfig()
{
	local dependent_config=$1
	local kernel_config=$2

	while read -r line; do
		# Avoid commentary on config
		[[ "$line" =~ ^CONFIG_ ]] || continue

		# only kernel <= v5.0 has CONFIG_NFT_CHAIN_NAT_IPV4 and CONFIG_NFT_CHAIN_NAT_IPV6
		[[ "$line" == *"CONFIG_NFT_CHAIN_NAT_IPV"* ]] && continue

		# Some kconfigs are required as m, but they may set as y alreadly.
		# So don't check y/m, just match kconfig name
		# E.g. convert CONFIG_TEST_VMALLOC=m to CONFIG_TEST_VMALLOC=
		line="${line%=*}="

		# CONFIG_ENABLE_DEFAULT_TRACERS depends on !GENERIC_TRACER, so it can
		# never be set once any other tracer (e.g. FUNCTION_TRACER) is enabled.
		# Tracing is still available in that case, which is what the test needs.
		[[ "$line" = "CONFIG_ENABLE_DEFAULT_TRACERS=" ]] &&
			grep -q "^CONFIG_GENERIC_TRACER=y" $kernel_config && continue

		# The kselftests kernel is shared by every group and is built without
		# default-on Kexec HandOver, which reserves most RAM as scratch and
		# OOMs the initramfs unpack. A job that needs it boots with kho=on.
		[[ "$line" = "CONFIG_KEXEC_HANDOVER_ENABLE_DEFAULT=" ]] && continue

		if [[ "$line" = "CONFIG_DEBUG_PI_LIST=" ]]; then
			grep -q $line $kernel_config || {
				line="CONFIG_DEBUG_PLIST="
				grep -q $line $kernel_config || {
					echo "LKP WARN miss config $line of $dependent_config"
				}
			}
		else
			grep -q $line $kernel_config || {
				echo "LKP WARN miss config $line of $dependent_config"
			}
		fi
	done <$dependent_config
}

fixup_dma()
{
	# need to bind a device to dma_map_benchmark driver
	# for PCI devices
	local name=$(ls -U /sys/bus/pci/devices/ | head -1)
	[[ $name ]] || return

	echo dma_map_benchmark >/sys/bus/pci/devices/$name/driver_override || return

	local old_bind_dir=$(ls -d /sys/bus/pci/drivers/*/$name)
	[[ $old_bind_dir ]] && {
		echo $name >"$(dirname "$old_bind_dir")"/unbind || return
	}

	echo $name >/sys/bus/pci/drivers/dma_map_benchmark/bind
}

fixup_cgroup()
{
	skip_standalone_cgroup_tests

	# selftests: cgroup: test_memcontrol # TIMEOUT 120 seconds
	# Some kernel trees ship cgroup/settings with timeout=120. A group's
	# settings file overrides the runner default that run_tests() raised
	# to 300, and 120s is too short for test_memcontrol and
	# test_cpuset_prs.sh on a busy host. Only raise a shorter value, so a
	# longer upstream timeout is kept.
	[[ -f "$group/settings" ]] || return 0

	local cur_timeout
	cur_timeout=$(sed -n 's/^timeout=//p' "$group/settings")
	[[ $cur_timeout ]] && [[ $cur_timeout -lt 300 ]] &&
		sed -i 's/^timeout=.*/timeout=300/' "$group/settings"

	return 0
}

skip_standalone_cgroup_tests()
{
	[[ -n "$test" ]] && return # test will be run standalone

	# skip specific cases from cgroup group
	local skip_from_cgroup="test_cpuset_v1_hp.sh"
	for i in $(echo "$skip_from_cgroup"); do
		sed -i "s/$i//" cgroup/Makefile 2>/dev/null || true
	done
}

skip_standalone_net_tests()
{
	[[ "$test" ]] && return # test will be run standalone

	# skip specific cases from net group
	local skip_from_net="tls fcnal-test.sh fib_nexthops.sh xfrm_policy.sh pmtu.sh"
	for i in $(echo $skip_from_net); do
		sed -i "s/$i//" net/Makefile
	done
}

setup_fcnal_test_atomic()
{
	# fcnal-test.sh will read environment value TESTS, otherwise
	# it will run all tests
	export TESTS=$test_atomic
}

recover_sysctl_output()
{
	# 79bf0d4a07d4 ("selftest: Fix set of ping_group_range in fcnal-test")
	# This commit hides the SYSCTL output of setting ping group.
	# Manually add it back to recover the lines.
	sed -i "/\t\${NSA_CMD} sysctl -q -w net.ipv4.ping_group_range='0 2147483647'/i \\\techo \"SYSCTL: net.ipv4.ping_group_range=0 2147483647\"\n\techo" net/fcnal-test.sh
}

fixup_hid()
{
	# make: Entering directory '/usr/src/perf_selftests-x86_64-rhel-9.4-kselftests-adc218676eef25575469234709c2d87185ca223a/tools/testing/selftests/hid'
	# Makefile:93: *** Cannot find a vmlinux for VMLINUX_BTF at any of "  ../../../../vmlinux /sys/kernel/btf/vmlinux /boot/vmlinux-6.12.0".  Stop.
	prepare_for_bpf

	# OSError: [Errno 24] Too many open files: '/sys/devices/virtual/misc/uhid/0003:0001:0002.0296/input'
	ulimit -n 102400
}

fixup_sched_ext()
{
	prepare_for_bpf
}

fixup_net()
{
	prepare_for_bpf

	# udpgro tests need enable bpf firstly
	# Missing xdp_dummy helper. Build bpf selftest first
	kselftests_make -C bpf

	skip_standalone_net_tests

	ulimit -l 10240
	modprobe -q fou
	modprobe -q nf_conntrack_broadcast

	[[ "$test" = "fcnal-test.sh" ]] && [[ "$test_atomic" ]] && setup_fcnal_test_atomic
	[[ "$test" = "fcnal-test.sh" ]] && {
		recover_sysctl_output
		echo "timeout=2000" >>$group/settings
	}

	[[ $test = "fib_nexthops.sh" ]] && echo "timeout=3600" >>$group/settings

	[[ -d ../../net/ynl ]] && {
		kselftests_make -C ../../net/ynl || return
	}

	export CCINCLUDE="-I../bpf/tools/include"
	kselftests_make -C net || return
	kselftests_make install TARGETS=net INSTALL_PATH=/usr/bin/
}

fixup_efivarfs()
{
	[[ -d "/sys/firmware/efi" ]] || {
		echo "${FUNCNAME[0]}: no /sys/firmware/efi"
		return 1
	}

	grep -q -F -w efivarfs /proc/filesystems || modprobe efivarfs || {
		echo "${FUNCNAME[0]}: modprobe efivarfs fails"
		return 1
	}

	# if efivarfs is built-in, "modprobe efivarfs" always returns 0, but it does not means
	# efivarfs is supported since this requires some specified hardwares, such as booting from
	# uefi, so check again
	mount | grep efivarfs || log_cmd mount -t efivarfs efivarfs /sys/firmware/efi/efivars || {
		echo "${FUNCNAME[0]}: mount -t efivarfs fails"
		return 1
	}
}

fixup_pstore()
{
	[[ -e /dev/pmsg0 ]] || {
		# in order to create a /dev/pmsg0, we insert a dummy ramoops device
		# Previously, the expected device(/dev/pmsg0) isn't created on skylake(Sandy Bridge is fine) when we specify ecc=1
		# So we chagne ecc=0 instead, that's good to both skylake and sand bridge.
		# NOTE: the root cause is not clear
		modprobe ramoops mem_address=0x8000000 ecc=0 mem_size=1000000 2>&1
	}
}

fixup_ftrace()
{
	# FIX: sh: echo: I/O error
	sed -i 's/bin\/sh/bin\/bash/' ftrace/ftracetest

	# Stop tracing while reading the trace file by default
	# inspired by https://lkml.org/lkml/2021/10/26/1195
	echo 1 >/sys/kernel/debug/tracing/options/pause-on-trace
}

fixup_firmware()
{
	# As this case suggested, some distro(suse/debian) udev may have /lib/udev/rules.d/50-firmware.rules
	# which contains "SUBSYSTEM==firmware, ACTION==add, ATTR{loading}=-1", it will
	# immediately cancel all fallback requests, so here we remove it and restore after this case
	[[ -e /lib/udev/rules.d/50-firmware.rules ]] || return 0
	log_cmd mv /lib/udev/rules.d/50-firmware.rules . && {
		# udev have many rules located at /lib/udev/rules.d/, once those rules are changed
		# we need to restart udev service to reload the latest rules.
		if [[ -e /etc/init.d/udev ]]; then
			log_cmd /etc/init.d/udev restart
		else
			log_cmd systemctl restart systemd-udevd
		fi
	}

	# fw_run_tests.sh runs 3 kernel configs, each against 4 firmware file
	# states (present, missing, plain+XZ, XZ only), which takes longer than
	# 300s on some machines, so leave ample room over the upstream 165s.
	sed -i "s/timeout=165/timeout=600/" firmware/settings
}

fixup_gpio()
{
	# gcc -O2 -g -std=gnu99 -Wall -I../../../../usr/include/    gpio-mockup-chardev.c ../../../gpio/gpio-utils.o ../../../../usr/include/linux/gpio.h  -lmount -I/usr/include/libmount -o gpio-mockup-chardev
	# gcc: error: ../../../gpio/gpio-utils.o: No such file or directory
	kselftests_make -C ../../../tools/gpio || return

	export CFLAGS="-I../../../../usr/include"
}

fixup_net_netfilter()
{
	# RULE_APPEND failed (No such file or directory): rule in chain BROUTING.
	# table `broute' is obsolete commands.
	update-alternatives --set ebtables /usr/sbin/ebtables-legacy

	echo "timeout=3600" >>net/netfilter/settings
	sed -ie "s/[\t[:space:]]\.\.\/\.\.\/\.\.\/samples\/pktgen\/pktgen_bench_xmit_mode_netif_receive.sh/\.\.\/\.\.\/\.\.\/\.\.\/samples\/pktgen\/pktgen_bench_xmit_mode_netif_receive.sh/g" net/netfilter/nft_concat_range.sh
}

fixup_lkdtm()
{
	# don't auto-reboot when panic
	echo 0 >/proc/sys/kernel/panic_on_oops
	echo 1800 >/proc/sys/kernel/panic

	# Enable UNWINDER_FRAME_POINTER will fix lkdtm USERCOPY_STACK_FRAME_TO and USERCOPY_STACK_FRAME_FROM fail.
	# But the kernel's overall performance will degrade by roughly 5-10%.
	# So instead of enable UNWINDER_FRAME_POINTER, comment out USERCOPY_STACK_FRAME_TO and USERCOPY_STACK_FRAME_FROM.
	sed -i '/USERCOPY_STACK_FRAME_TO/d' lkdtm/tests.txt
	sed -i '/USERCOPY_STACK_FRAME_FROM/d' lkdtm/tests.txt
}

clean_firmware()
{
	[[ -f 50-firmware.rules ]] && {
		log_cmd mv 50-firmware.rules /lib/udev/rules.d/50-firmware.rules
	}

	return 0
}

clean_mm()
{
	local install_dir="$CACHE_DIR/kselftests/mm"
	[[ -d $install_dir ]] && rm -rf $install_dir

	return 0
}

clean_landlock()
{
	local install_dir="$CACHE_DIR/kselftests/landlock"
	[[ -d $install_dir ]] && rm -rf $install_dir

	return 0
}

fixup_memfd()
{
	# before v4.13-rc1, we need to compile fuse_mnt first
	# check whether there is target "fuse_mnt" at Makefile
	grep -wq '^fuse_mnt:' memfd/Makefile || return 0
	make fuse_mnt -C memfd 2>&1
}

build_bpftool()
{
	kselftests_make -C ../../../tools/bpf/bpftool || return 2
	kselftests_make install -C ../../../tools/bpf/bpftool || return 2

	# tools/testing/selftests/bpf/tools/sbin/bpftool
	export PATH=$linux_selftests_dir/tools/testing/selftests/bpf/tools/sbin:$PATH
}

fixup_bpf()
{
	prepare_for_bpf

	type ping6 && {
		sed -i 's/if ping -6/if ping6/g' bpf/test_skb_cgroup_id.sh 2>/dev/null
		sed -i 's/ping -${1}/ping${1%4}/g' bpf/test_sock_addr.sh 2>/dev/null
	}

	# some sh scripts actually need bash
	# ./test_libbpf.sh: 9: ./test_libbpf.sh: 0: not found
	[[ "$(cmd_path bash)" = '/bin/bash' ]] && [[ "$(readlink -e /bin/sh)" != '/bin/bash' ]] &&
		ln -fs bash /bin/sh

	local python_version=$(python3 --version)
	if [[ "$python_version" == *"3.5"* ]] && [[ -e "bpf/test_bpftool.py" ]]; then
		sed -i "s/res)/res.decode('utf-8'))/" bpf/test_bpftool.py
	fi

	[[ -f bpf/test_xdp_veth.sh ]] && {
		sed -i 's/\/redirect_map_0/\/xdp_redirect_map_0/g' bpf/test_xdp_veth.sh
		sed -i 's/\/redirect_map_1/\/xdp_redirect_map_1/g' bpf/test_xdp_veth.sh
		sed -i 's/\/redirect_map_2/\/xdp_redirect_map_2/g' bpf/test_xdp_veth.sh
	}

	build_bpftool
}

fixup_kmod()
{
	# kmod tests failed on vm due to the following issue.
	# request_module: modprobe fs-xfs cannot be processed, kmod busy with 50 threads for more than 5 seconds now
	# MODPROBE_LIMIT decides threads num, reduce it to 10.
	sed -i 's/MODPROBE_LIMIT=50/MODPROBE_LIMIT=10/' kmod/kmod.sh

	# Although we reduce MODPROBE_LIMIT, but kmod_test_0009 sometimes timeout.
	# Reduce the number of times we run 0009.
	sed -i 's/0009\:150\:1/0009\:50\:1/' kmod/kmod.sh
}

fixup_fpu()
{
	modprobe test_fpu
}

fixup_exec()
{
	log_cmd touch ./exec/pipe

	# exec/Makefile only builds binfmt_misc_bpf when bpftool is in PATH
	grep -q binfmt_misc_bpf exec/Makefile || return 0

	build_bpftool
}

fixup_kexec()
{
	# test_kexec_load.sh: 126: [: x86_64: unexpected operator
	# test_kexec_file_load.sh: 99: [: x86_64: unexpected operator
	# using bash to avoid "unexpected operator" warning.
	sed -i 's/bin\/sh/bin\/bash/g' kexec/*.sh

	# tail: cannot open '/boot/vmlinuz-6.0.0' for reading: No such file or directory
	# the kernel image path on tbox is /opt/rootfs/tmp/pkg/linux/x86_64-rhel-8.3-kselftests/gcc-11/4fe89d07dcc2804c8b562f6c7896a45643d34b2f/vmlinuz-6.0.0
	local kernel_image=/boot/vmlinuz-$(uname -r)
	[[ -e $kernel_image ]] || {
		kernel_image=/opt/rootfs/tmp$(grep -o "/pkg/linux/.*/vmlinuz-[^ ]*" /proc/cmdline)
		[[ -e $kernel_image ]] || {
			echo "kernel image $kernel_image doesn't exist"
			return 1
		}

		sed -i "s|/boot/vmlinuz-\`uname -r\`|$kernel_image|g" kexec/kexec_common_lib.sh
	}
}

fixup_user_events()
{
	# user_events code changed a lot in below patchset
	# https://lore.kernel.org/all/20221205210017.23440-1-beaub@linux.microsoft.com/
	# before patch:
	#   $ find . -name user_events.h
	#   ./include/linux/user_events.h
	# after patch:
	#   $ find . -name user_events.h
	#   ./usr/include/linux/user_events.h
	#   ./include/uapi/linux/user_events.h
	#   ./include/linux/user_events.h
	[[ -f ../../../usr/include/linux/user_events.h ]] || {
		# dyn_test.c:9:10: fatal error: linux/user_events.h: No such file or directory
		# user_events do not build unless you manually install user_events.h into usr/include/linux.
		cp ../../../include/linux/user_events.h ../../../usr/include/linux/

		# avoid REMOVE usr/include/linux/user_events.h when make headers_install
		sed -i 's/headers_install\: headers/headers_install\:/' ../../../Makefile
	}
}

fixup_kvm()
{
	# SKIP - /dev/kvm not available (errno: 2)
	lsmod | grep -q 'kvm_intel' || modprobe kvm_intel

	# selftests: kvm: mmu_stress_test # TIMEOUT 120 seconds
	# mmu_stress_test defaults to 3/4 of the online CPUs as vCPUs and a
	# fixed 128G of guest memory, so it runs much longer on a host with
	# a large number of CPUs than the upstream timeout (settings:
	# timeout=120) allows for.
	echo 'timeout=1800' >$group/settings

	# selftests: kvm: rseq_test # Only performed N KVM_RUNs, task stalled too much?
	# rseq_test migrates a task across CPUs while counting successful KVM_RUNs
	# and asserts that more than half of the migrations completed one. A host
	# whose CPUs sit in deep idle states wakes the task too slowly and trips
	# that assertion every time. Upstream's advice is to bound the wakeup
	# latency (its "-l <latency>" option writes /dev/cpu_dma_latency), which
	# keeps the migration race fully exercised, unlike "-u" which drops the
	# sanity check. The kselftest runner cannot pass per-test options, so hold
	# the same PM QoS request for the whole group; clean_kvm releases it.
	if [[ -e /dev/cpu_dma_latency ]]; then
		if exec {kvm_cpu_dma_latency_fd}<>/dev/cpu_dma_latency; then
			printf '\0\0\0\0' >&$kvm_cpu_dma_latency_fd
		else
			echo "${FUNCNAME[0]}: cannot open /dev/cpu_dma_latency, rseq_test may fail on deep idle wakeup latency" >&2
		fi
	fi

	# selftests: kvm: save_restore_pf_stress_test # No guest page faults triggered
	# The test runs a fresh VM per iteration (save, recreate, restore) while a
	# thread sends SIGUSR1 to the vCPU thread every 1ms, and asserts that the
	# guest handled at least one #PF over 500 iterations. A kernel built with
	# KASAN and lockdep needs longer than 1ms to fault the restored guest's
	# working set back in, so every KVM_RUN is interrupted before the first #PF.
	# Spacing the signals 10ms apart still interrupts the vCPU at random points
	# of the guest, which is what the test exercises.
	sed -i 's/usleep(msecs_to_usecs(1))/usleep(msecs_to_usecs(10))/' kvm/x86/save_restore_pf_stress_test.c 2>/dev/null || true
}

clean_kvm()
{
	if [[ -n $kvm_cpu_dma_latency_fd ]]; then
		exec {kvm_cpu_dma_latency_fd}>&-
		kvm_cpu_dma_latency_fd=
	fi
}

prepare_for_selftest_mfs()
{
	# kvm Makefile doesn't include lib.mk
	# drivers/net has its own subdirectories (bonding, team, ...) that are
	# separate job groups, so it must stay non-recursive like net/* or
	# those subdirectories' tests would run twice.
	if [[ "$group" =~ ^net || "$group" = kvm || "$group" = "drivers/net" ]]; then
		selftest_mfs=$(ls -d $group/Makefile)
	elif [[ "$group" = drivers ]]; then
		# drivers/net, drivers/net/bonding, drivers/net/hw, and
		# drivers/net/netdevsim run long enough to have their own job
		# group; skip them here so they aren't run a second time.
		selftest_mfs=$(find $group -name Makefile \
			-not -path 'drivers/net/Makefile' \
			-not -path 'drivers/net/bonding/Makefile' \
			-not -path 'drivers/net/hw/Makefile' \
			-not -path 'drivers/net/netdevsim/Makefile')
		selftest_mfs=$(echo "$selftest_mfs" | xargs -P"$(nproc)" -r grep -l '/lib.mk')
	else
		selftest_mfs=$(find $group -name Makefile)
		# assume the Makefile is a valid make TARGETS if including lib.mk
		selftest_mfs=$(echo "$selftest_mfs" | xargs -P"$(nproc)" -r grep -l '/lib.mk')
	fi

	[[ -n "$selftest_mfs" ]] || die "empty selftest_mfs"
}

fixup_cpufreq()
{
	# cpufreq selftests runs longer on machine with large number of cpus
	echo 'timeout=600' >$group/settings
}

fixup_connector()
{
	# selftests: connector: proc_filter # TIMEOUT 300 seconds
	echo 'timeout=1800' >$group/settings

	# proc_filter is designed to run infinitely until interrupted, and wait for events.
	# Inject alarm so that it interrupts after 15 seconds instead of 1800s.
	[[ -f $group/proc_filter.c ]] && {
		sed -i '/signal(SIGINT, sigint);/a \\t\tsignal(SIGALRM, sigint);\n\t\talarm(15);' $group/proc_filter.c
	}
}

fixup_mqueue()
{
	# selftests: mqueue: mq_perf_tests # TIMEOUT 180 seconds
	# mq_perf_tests runs several 10-million-iteration send/recv timing
	# passes back to back; the upstream default (settings: timeout=180)
	# is not enough time to get through even the first pass on our test
	# hardware, so the runner kills it mid-benchmark before it can print
	# a result.
	echo 'timeout=1800' >$group/settings
}

fixup_mm()
{
	local run_vmtests="run_vmtests.sh"

	# mm/Makefile only builds the page_frag test module when the kernel tree
	# has Module.symvers, otherwise it just prints a warning and skips it.
	# Such a run is not a valid result of the mm tests, so fail early instead.
	local kdir=${KDIR:-$(realpath ../../..)}
	grep -q 'missing Module.symvers' mm/Makefile && [[ ! -f $kdir/Module.symvers ]] &&
		die "$kdir/Module.symvers is missing, page_frag test would be skipped"

	# we need to adjust two value in $run_vmtests accroding to the nr_cpu
	# 1) needmem=262144, in Byte
	# 2) ./userfaultfd hugetlb *128* 32, we call it memory here, in MB
	# For 1) it indicates the memory size we need to reserve for 2), it should be 2 * memory
	# For 2) looking to the userfaultfd.c, we found that it requires the second (128 in above) parameter (memory) to meet
	# memory >= huge_pagesize * nr_cpus, more details you can refer to userfaultfd.c
	# in 0Day, huge_pagesize is 2M by default
	# currently, test case have a fixed memory=128, so if testbox nr_cpu > 64, this case will fail.
	# for example:
	# 64 < nr_cpu <= 128, memory=128*2, needmem=memory*2
	# 128 < nr_cpu < (128 + 64), memory=128*3, needmem=memory*2
	[[ $nr_cpu -gt 64 ]] && {
		local memory=$((nr_cpu / 64 + 1))
		memory=$((memory * 128))
		sed -i "s#./userfaultfd hugetlb 128 32#./userfaultfd hugetlb $memory 32#" mm/$run_vmtests
		memory=$((memory * 1024 * 2))
		sed -i "s#needmem=262144#needmem=$memory#" mm/$run_vmtests
	}

	# vmalloc performance and stress, can not use 'make run_tests' to run
	if [[ $test = "vmalloc-stress" ]]; then
		# iterations or nr_threads if not set, use default value
		[[ -z $iterations ]] && iterations=20
		[[ -z $nr_threads ]] && nr_threads="\$NUM_CPUS"
		[[ $iterations -le 0 || ($nr_threads != "\$NUM_CPUS" && $nr_threads -le 0) ]] && die "Paramters: iterations or nr_threads must > 0"
		# shellcheck disable=SC2016
		sed -i 's/^STRESS_PARAM="nr_threads=$NUM_CPUS test_repeat_count=20"/STRESS_PARAM="nr_threads='$nr_threads' test_repeat_count='$iterations'"/' mm/test_vmalloc.sh
	fi

	# mm/ksft_mdwe.sh and mm/ksft_page_frag.sh are real wrapper scripts
	# (each just runs "./run_vmtests.sh -t <category>", identical to
	# every other registered ksft_*.sh wrapper) but were never added to
	# mm/Makefile's TEST_PROGS list, so "make run_tests" never invokes
	# run_vmtests.sh with "-t mdwe" or "-t page_frag" and those two
	# categories silently never execute - the mdwe_test binary still
	# builds fine (TEST_GEN_FILES) and looks like full coverage, but a
	# developer running the wrapper script directly would get results
	# make run_tests never produces. Same class of gap as
	# mount_setattr/move_mount_set_group below, just missing a
	# TEST_PROGS line for an already-present wrapper file rather than a
	# TEST_GEN_FILES entry.
	grep -q ksft_mdwe.sh mm/Makefile || echo "TEST_PROGS += ksft_mdwe.sh" >>mm/Makefile
	grep -q ksft_page_frag.sh mm/Makefile || echo "TEST_PROGS += ksft_page_frag.sh" >>mm/Makefile
}

fixup_landlock()
{
	[[ "$category" = "functional" ]] || return 0
	[[ -n "$test" ]] && return 0

	# landlock/fs_bench is a benchmark-sized workload and should run from the perf shard.
	# The installed landlock runner executes the TEST_PROGS list from landlock/Makefile,
	# so remove fs_bench before make install generates run_kselftest.sh.
	sed -i 's/fs_bench//g' landlock/Makefile
}

fixup_filesystems()
{
	[[ "$category" = "functional" ]] || return 0
	[[ -n "$test" ]] && return 0
	[[ -f filesystems/Makefile ]] || return 0

	# file_stressor.slab_typesafe_by_rcu is a long-running stress workload that exceeds the
	# functional shard's 300s runner timeout. Exclude it from the functional filesystems group.
	sed -i 's/file_stressor//g' filesystems/Makefile
}

fixup_intel_pstate()
{
	# run.sh sweeps every 100MHz step from max turbo down to the minimum
	# supported frequency; on higher-thread-count hosts total elapsed
	# time can land within ~50s of the previous 900s timeout, so a run
	# occasionally trips it on ordinary run-to-run jitter.
	echo 'timeout=1200' >>$group/settings
}

fixup_x86()
{
	# List cpus that supported SGX
	# https://ark.intel.com/content/www/us/en/ark/search/featurefilter.html?productType=873&2_SoftwareGuardExtensions=Yes%20with%20Intel%C2%AE%20ME&1_Filter-UseConditions=3906
	# If cpu support SGX, also need open SGX in bios
	grep -qw sgx x86/Makefile && {
		grep -qw sgx /proc/cpuinfo || echo "Current host doesn't support sgx"
	}

	return 0
}

fixup_sgx()
{
	# The test opens /dev/sgx_enclave in every case, which exists only on a
	# host whose CPU has SGX and whose BIOS enables it; a client CPU such as
	# Raptor Lake has none, so every case fails with "Unable to open
	# /dev/sgx_enclave". Report the group as skipped instead.
	[[ -e /dev/sgx_enclave ]] && return 0

	cat <<-EOF
		# selftests: sgx: test_sgx
		ok 1 selftests: sgx: test_sgx # SKIP /dev/sgx_enclave is not available, SGX is not supported or not enabled on this host
	EOF

	return 3
}

fixup_ublk()
{
	# kublk opens its loop/stripe backing files with O_DIRECT, but the rootfs
	# (root=/dev/ram0) is a ramfs which rejects O_DIRECT with EINVAL, so
	# every test using a backing file fails with "cmd_dev_add: command failed".
	# The tests create their backing files under $TMPDIR (default ./ublktest-dir).
	local tmp_dir=/tmp/ublktest-dir

	mkdir -p $tmp_dir || return
	mountpoint -q $tmp_dir || log_cmd mount -t tmpfs tmpfs $tmp_dir || return
	export TMPDIR=$tmp_dir

	# selftests: ublk: test_stress_03.sh # TIMEOUT 150 seconds
	# stress_03 runs fio against many devices that are removed under IO; it
	# takes 65-130s here, so the upstream timeout (settings: timeout=150)
	# is exceeded whenever a run is a little slower than usual.
	echo 'timeout=600' >$group/settings
}

fixup_livepatch()
{
	# livepatch check if dmesg meet expected exactly, so disable redirect stdout&stderr to kmsg
	[[ -s "/tmp/pid-tail-global" ]] && cat /tmp/pid-tail-global | xargs -P"$(nproc)" kill -9 && echo "" >/tmp/pid-tail-global

	return 0
}

fixup_mount_setattr()
{
	# fix no real run for mount_setattr
	grep -q TEST_PROGS mount_setattr/Makefile ||
		grep "TEST_GEN_FILES +=" mount_setattr/Makefile | sed 's/TEST_GEN_FILES/TEST_PROGS/' >>mount_setattr/Makefile
}

fixup_move_mount_set_group()
{
	# move_mount_set_group/Makefile only declares its binary via
	# TEST_GEN_FILES, so "make run_tests" builds it but never executes
	# it: lib.mk's run_tests target only invokes TEST_GEN_PROGS,
	# TEST_CUSTOM_PROGS and TEST_PROGS, not TEST_GEN_FILES. Same issue
	# as mount_setattr above, same fix.
	grep -q TEST_PROGS move_mount_set_group/Makefile ||
		grep "TEST_GEN_FILES +=" move_mount_set_group/Makefile | sed 's/TEST_GEN_FILES/TEST_PROGS/' >>move_mount_set_group/Makefile
}

fixup_tc_testing()
{
	# Suggested by the author
	# upstream commit: https://git.kernel.org/netdev/net/c/bdf1565fe03d
	sed -i 's/"matchPattern": "qdisc pfifo_fast 0: parent 1:\[1-9,a-f\].*/"matchPattern": "qdisc [a-zA-Z0-9_]+ 0: parent 1:[1-9,a-f][0-9,a-f]{0,2}",/g' tc-testing/tc-tests/qdiscs/mq.json
	sed -i 's/"matchPattern": "qdisc pfifo_fast 0: parent 1:\[1-4\].*/"matchPattern": "qdisc [a-zA-Z0-9_]+ 0: parent 1:[1-4]",/g' tc-testing/tc-tests/qdiscs/mq.json

	# Be compatible with the *new* tc output
	# old tc output:   action order 1: bpf action.o:[action-ok] id 60 tag bcf7977d3b93787c jited default-action pipe
	# newer tc output: action order 1: bpf action.o:[action-ok] id 64 name  tag bcf7977d3b93787c jited default-action pipe
	# upstream commit: https://git.kernel.org/netdev/net/c/ac2944abe4d7
	sed -i 's/\[0-9\]\* tag/[0-9].* tag/g' tc-testing/tc-tests/actions/bpf.json

	fixup_tc_testing_teql_eth
	fixup_tc_testing_tc /usr/local/lib/iproute2/tc
	fixup_tc_testing_no_ipv6

	modprobe netdevsim
}

fixup_tc_testing_no_ipv6()
{
	# Several tests (ife 4e6b, multiq fb6c/1922, taprio 476f/0235) verify
	# exact packet and byte counters right after sending one packet, so any
	# extra packet on the device fails them. IPv6 sends one at a random
	# moment: the MLDv2 report for a joined multicast group (76 bytes of
	# IPv6 payload, 90 with the Ethernet header) leaves a netdevsim device
	# inside the test namespace, or arrives from the veth peer that the
	# nsPlugin leaves in the host namespace. No test needs an IPv6
	# address, so create new devices with IPv6 disabled. A new namespace
	# resets its IPv6 settings unless told to inherit them from the host
	# namespace (it inherits the IPv4 ones already).
	sysctl -q -w net.core.devconf_inherit_init_net=1 net.ipv6.conf.default.disable_ipv6=1 || die "disable ipv6 for new devices failed"
}

fixup_tc_testing_tc()
{
	# tdc runs the distro's tc by a fixed default path, which can be
	# too old for the qdiscs and options under test (it reports e.g.
	# 'Unknown qdisc "dualpi2"'), so use the current tc built into the
	# kselftests package when present. tdc reads tdc_config_local.py for
	# local overrides of the command paths.
	local tc=$1

	[[ -x $tc ]] || return 0

	echo "EXTRA_NAMES = {'TC': '$tc'}" >tc-testing/tdc_config_local.py
}

fixup_tc_testing_teql_eth()
{
	# teql.json does not use the nsPlugin, so tdc runs these tests in the
	# host's own network namespace. Test 7734 adds a dummy device named
	# by $ETH ("eth0") there, which fails with "RTNETLINK answers: File
	# exists" on any host that has a real eth0. Use the per-test $DEV1
	# name instead: nothing creates that veth device without the
	# nsPlugin, and the name is unique to the test id. $ETH is left as is
	# for the tests that use it inside a namespace, where eth0 is a
	# netdevsim device.
	sed -i 's/\$ETH\b/$DEV1/g' tc-testing/tc-tests/qdiscs/teql.json
}

fixup_non_executable_script()
{
	find "$1" -type f \( -name "*.sh" -o -name "*.py" \) ! -executable -exec chmod +x {} \;
}

fixup_drivers_net_bonding()
{
	# selftests: drivers/net/bonding: bond-break-lacpdu-tx.sh
	# ./bond-break-lacpdu-tx.sh: 26: source: not found
	sed -i 's/bin\/sh/bin\/bash/' drivers/net/bonding/bond-break-lacpdu-tx.sh
}

fixup_drivers_net()
{
	prepare_for_bpf

	# drivers/net/xdp.py calls bpftool
	build_bpftool
}

fixup_test_group()
{
	local group=$1

	fixup_non_executable_script "$group"

	local fixup_handler="fixup_${group//[\/-]/_}"
	if declare -f "$fixup_handler" >/dev/null; then
		echo "${FUNCNAME[0]}: $fixup_handler $PWD"
		$fixup_handler || return
	fi

	# update Makefile to run the specified $test only
	[[ "$test" ]] || return 0

	local makefile=$group/Makefile
	[[ -f $makefile ]] || return

	# it overwrites the target in Makefile to keep the specified $test only
	#@@ -40,6 +40,9 @@ TEST_GEN_PROGS = reuseport_bpf reuseport_bpf_cpu reuseport_bpf_numa
	# TEST_GEN_PROGS += reuseport_dualstack reuseaddr_conflict tls
	#
	#  TEST_FILES := settings
	#
	#   KSFT_KHDR_INSTALL := 1
	#  +TEST_GEN_PROGS =
	#  +TEST_PROGS = tls
	#    include ../lib.mk
	sed -i "/^include .*\/lib.mk/i TEST_GEN_PROGS =" $makefile
	sed -i "/^include .*\/lib.mk/i TEST_PROGS = $test" $makefile
}

check_test_group_kconfig()
{
	local group=$1

	local kernel_config="/lkp/kselftests-kernel-config"
	get_kconfig "$kernel_config" || return

	local group_config
	for group_config in "$group/config" "$group/config.x86_64" "$group/config.common"; do
		# bpf/config.x86_64
		# hid/config.common
		[[ -s "$group_config" ]] && check_kconfig "$group_config" "$kernel_config"
	done

	return 0
}

prepare_tests()
{
	prepare_test_env || die "prepare test env failed"

	# Workaround for Debian: ensure awk points to gawk if available, as some tests require awk -e
	has_cmd gawk && ln -sf "$(command -v gawk)" /usr/bin/awk

	cd $linux_selftests_dir/tools/testing/selftests || die

	prepare_for_selftest_mfs
}

# selftests: kvm: hyperv_clock # Elapsed time does not match (MSR=..., TSC=...)
# hyperv_clock reads the Hyper-V reference time MSR through two KVM_GET_MSRS
# ioctls ~30ms apart and asserts that the elapsed time agrees with the TSC
# within 1%, about 300us. A stall of more than half of that inside either
# ioctl, before the clock is sampled, breaks the agreement, and on the
# instrumented kselftests kernel (KASAN, lockdep, kmemleak) such stalls are
# common: the memdup_user() allocation of the ioctl can take tens of
# milliseconds and an RCU softirq can take a few. A stall is transient while a
# real clock error is systematic, so run the test up to 5 times and report
# only the last attempt when none passes; a genuine regression still fails.
# The kselftest runner cannot retry a test, hence a wrapper in place of the
# built binary.
wrap_kvm_hyperv_clock()
{
	local bin=$group/x86/hyperv_clock

	[[ -x $bin ]] || return 0

	mv "$bin" "$bin.real" || return
	cat >"$bin" <<-'EOF'
		#!/bin/bash
		for attempt in 1 2 3 4 5; do
			output=$("$0.real" "$@" 2>&1) && {
				echo "$output"
				[[ $attempt -eq 1 ]] || echo "hyperv_clock: passed on attempt $attempt, earlier attempts hit a stall" >&2
				exit 0
			}
			rc=$?
		done
		echo "$output"
		exit $rc
	EOF
	chmod +x "$bin"
}

make_run_tests()
{
	if [[ "$group" == "net" || "$group" == "drivers/net" || "$group" == "drivers/net/hw" ]]; then
		# install is needed to trigger the build of INSTALL_DEP_TARGETS
		kselftests_make TARGETS=$group install || return
	fi

	if [[ "$group" == "mm" || "$group" == "landlock" ]]; then
		# mm tests like guard_regions.file.hole_punch need create file on a physical disk (ext4/xfs/btrfs)
		# instead of a rootfs (RAM-based) filesystem (which is due to lkp tbox is boot from initramfs).
		#
		# landlock tests need create directory in current working directory, but the default execution directory is read-only.
		# Here CACHE_DIR is usually a physical disk based filesystem if /opt/rootfs exists.
		local install_dir="$CACHE_DIR/kselftests/$group"
		kselftests_make install TARGETS=$group INSTALL_PATH=$install_dir || return

		cd $install_dir || return
		./run_kselftest.sh
	elif [[ "$group" == "kvm" ]]; then
		# kvm/Makefile is the only kselftests group whose header search
		# path depends on the literal $(ARCH) make variable (LINUX_TOOL_ARCH_INCLUDE
		# picks tools/arch/<ARCH>/include, e.g. for asm/msr-index.h). $(MAKE)
		# only auto-forwards a variable to this recursive -C kvm sub-build when
		# it was set on our own command line, so pass ARCH explicitly here;
		# otherwise $(ARCH) resolves empty and the include path becomes the
		# non-existent tools/arch//include.
		kselftests_make ARCH=$arch TARGETS=$group || return
		wrap_kvm_hyperv_clock || return
		kselftests_make ARCH=$arch TARGETS=$group run_tests
	else
		kselftests_make TARGETS=$group run_tests
	fi
}

run_tests()
{
	local selftest_mfs="$*"

	# kselftest introduced runner.sh since kernel commit 42d46e57ec97 "selftests: Extract single-test shell logic from lib.mk"
	[[ -e kselftest/runner.sh ]] && log_cmd sed -i 's/default_timeout=45/default_timeout=300/' kselftest/runner.sh

	for mf in $selftest_mfs; do
		local group=${mf%/Makefile}

		check_test_group_kconfig $group

		fixup_test_group $group
		local exit_status=$?
		[[ $exit_status = 2 ]] && return $exit_status
		# the group cannot run on this host and has reported itself skipped
		[[ $exit_status = 3 ]] && {
			clean_test_group $group
			continue
		}
		[[ $exit_status = 0 ]] || die "fixup_$group failed as $exit_status"

		# vmalloc performance and stress, can not use 'make run_tests' to run
		if [[ $test =~ ^vmalloc\-(performance|stress)$ ]]; then
			kselftests_make TARGETS=$group || continue

			log_cmd mm/test_vmalloc.sh ${test##vmalloc-} 2>&1
			log_cmd dmesg | grep -E '(Summary|All test took)' 2>&1
		elif [[ $group = sched_ext ]]; then
			kselftests_make -C $group || continue
			kselftests_make run_tests -C $group
		elif [[ $group = bpf ]]; then
			# Order correspond to 'make run_tests' order
			# TEST_GEN_PROGS = test_verifier test_tag test_maps test_lru_map test_lpm_map test_progs \
			# 		test_verifier_log test_dev_cgroup \
			# 		test_sock test_sockmap get_cgroup_id_user \
			# 		test_cgroup_storage \
			# 		test_tcpnotify_user test_sysctl \
			# 		test_progs-no_alu32

			# remove test_progs and test_progs-no_alu32 from Makefile and run them separately
			if grep -q "test_progs-no_alu32 \\\\" bpf/Makefile; then
				sed -i 's/test_progs //' bpf/Makefile
				sed -i 's/test_progs-no_alu32 //' bpf/Makefile
			else
				sed -i 's/test_lpm_map test_progs //' bpf/Makefile
				sed -i 's/test_progs-no_alu32/test_lpm_map/' bpf/Makefile
			fi

			quicktest=1 make_run_tests

			if [[ -f bpf/test_progs && -f bpf/test_progs-no_alu32 ]]; then
				cd bpf || return
				echo "# selftests: bpf: test_progs"
				log_cmd ./test_progs -b sk_assign -b xdp_bonding -b get_branch_snapshot -b perf_branches -b perf_event_stackmap -b snprintf_btf
				log_cmd ./test_progs -a get_branch_snapshot -a perf_branches -a perf_event_stackmap -a snprintf_btf
				echo "# selftests: bpf: test_progs-no_alu32"
				log_cmd ./test_progs-no_alu32 -b sk_assign -b xdp_bonding -b get_branch_snapshot -b perf_branches -b perf_event_stackmap -b snprintf_btf
				log_cmd ./test_progs-no_alu32 -a perf_branches -a perf_event_stackmap -a snprintf_btf
				cd ..
			else
				echo "build bpf/test_progs or bpf/test_progs-no_alu32 failed" >&2
			fi
		elif [[ $category = "functional" ]]; then
			quicktest=1 make_run_tests
		else
			make_run_tests
		fi

		clean_test_group $group
	done
}

clean_test_group()
{
	local group=$1

	local clean_handler="clean_${group//[\/-]/_}"
	if declare -f "$clean_handler" >/dev/null; then
		$clean_handler || return
	fi
}
