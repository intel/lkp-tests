#!/bin/bash

. $LKP_SRC/lib/install.sh
. $LKP_SRC/lib/reproduce-log.sh
. $LKP_SRC/lib/env.sh
. $LKP_SRC/lib/common.sh

fixup_kdir()
{
	# link /lib/modulers/`uname -r`/build to linux_modbuild_dir
	local linux_modbuild_dir=$(get_linux_src_dir "linux-modbuild-*")
	[ -z "$linux_modbuild_dir" ] && return

	kdir="/lib/modules/$(uname -r)/build"
	[ "$linux_modbuild_dir" != "$kdir" ] && ln -snvf "$linux_modbuild_dir" "$kdir"
}

build_module()
{
	local mdir=$1

	local benchmark_path=$(get_benchmark_path)

	# These LTP kernel modules predate C99 and rely on implicit function
	# declarations and int-to-pointer assignments that GCC < 14 only
	# warned about. GCC 14 made -Wimplicit-function-declaration and
	# -Wint-conversion hard errors by default, which blocks the build
	# even for modules that don't otherwise depend on removed kernel
	# APIs. This is upstream LTP source, not owned by LKP, so restore
	# the pre-GCC-14 warning severity via KCFLAGS instead of patching it.
	if log_cmd make -j"${nr_cpu}" -C "$kdir" M="$benchmark_path"/"$mdir" \
		KCFLAGS="-Wno-implicit-function-declaration -Wno-int-conversion" 2>&1; then
		cp $benchmark_path/$mdir/*.ko $benchmark_path/testcases/bin/
		echo "build_module ${mdir##*/}: pass"
	else
		# The module is built against the kernel under test, so a failure here
		# can come from the kernel (for example a tools/objtool older than the
		# kernel's Makefile); record it as a stat to let it be bisected instead
		# of leaving only the later "Failed to find module" TCONF.
		echo "build_module ${mdir##*/}: fail"
	fi
}

# Upstream LTP renamed testcases/kernel/firmware/fw_load_kernel to
# testcases/kernel/firmware/fw_load; build whichever one the checkout has.
build_fw_load_module()
{
	local benchmark_path=$(get_benchmark_path)
	local dir

	for dir in fw_load fw_load_kernel; do
		[ -d "$benchmark_path/testcases/kernel/firmware/$dir" ] || continue
		build_module "testcases/kernel/firmware/$dir"
		return
	done
}

# aslr01 (testcases/kernel/security/aslr/aslr01.c) TCONFs when no dynamic
# library loaded into the test process is at least as large as the system's
# hugepage size, and the fix it documents is `export LD_PRELOAD=...`.
# Setting LD_PRELOAD in fixup_test() does not reach the test process though:
# kirk, LTP's runner, forwards only an explicit allowlisted set of
# environment variables (libkirk/ltp.py's SUPPORTED_ENV, plus LTP_/TST_
# prefixes) when it spawns each test, and LD_PRELOAD is not in that set.
# Instead, shadow the installed `aslr01` binary with a wrapper of the same
# name earlier on PATH; the wrapper sets LD_PRELOAD only for the aslr01
# process it execs, so no other test or process on the shared testbox is
# affected.
setup_aslr01_ld_preload()
{
	has_cmd gcc || {
		echo "gcc not found, skip aslr01 LD_PRELOAD wrapper" >&2
		return
	}

	local benchmark_path=$(get_benchmark_path)
	local aslr01_bin="$benchmark_path/testcases/bin/aslr01"
	[[ -f "$aslr01_bin" ]] || return

	local hugepage_size=$(awk '/^Hugepagesize:/ {print $2 * 1024; exit}' /proc/meminfo)
	[[ -z "$hugepage_size" ]] && hugepage_size=2097152

	local pad_src="$TMP/aslr01-preload.c"
	cat >"$pad_src" <<-EOF
		static const char aslr01_preload_pad[$hugepage_size] = { 1 };

		int aslr01_preload_marker(void)
		{
			return aslr01_preload_pad[0];
		}
	EOF

	local pad_lib="$TMP/aslr01-preload.so"
	log_cmd gcc -shared -fPIC -o "$pad_lib" "$pad_src" || return

	mv "$aslr01_bin" "$aslr01_bin.orig"

	local wrapper_dir="$TMP/aslr01-wrapper"
	mkdir -p "$wrapper_dir"
	cat >"$wrapper_dir/aslr01" <<-EOF
		#!/bin/sh
		export LD_PRELOAD=$pad_lib
		exec $aslr01_bin.orig "\$@"
	EOF
	chmod +x "$wrapper_dir/aslr01"

	export PATH="$wrapper_dir:$PATH"
}

is_excluded()
{
	test=$1
	local exclude_file=$(get_pkg_dir ltp)/addon/exclude
	cp $exclude_file ./exclude

	# regex match
	grep -v '^#' "$exclude_file" | grep -w "^${test}:.*:regex$" | awk -F: 'NF == 3 {print $2}' |
		while read -r regex; do
			echo "# regex: $regex generated" >>./exclude
			cat runtest/$test | awk '{print $1}' | grep -G "$regex" | awk -v prefix=$test":" '$0=prefix$0' >>./exclude
		done

	orig_test=$(echo "$test" | sed 's/-[0-9]\{2\}$//')
	grep -v '^#' ./exclude | grep -w "^$orig_test" | awk -F: 'NF == 2' |
		while read -r i; do
			ignore=$(echo $i | awk -F: '{print $2}')
			grep -q "^${ignore}" runtest/${test} || continue
			sed -i "s/^${ignore} /#${ignore} /g" runtest/${test}
			echo "<<<test_start>>>"
			echo "tag=${ignore}"
			echo "${ignore} 0 exclude"
			echo "<<<test_end>>>"
		done
}

fixup_env()
{
	# install mkisofs which is linked to genisoimage
	has_cmd mkisofs || {
		genisoimage=$(cmd_path genisoimage)
		if [ -n "$genisoimage" ]; then
			log_cmd ln -sf "$genisoimage" /usr/bin/mkisofs
		else
			echo "can not install mkisofs"
		fi
	}

	set_iptables_path
}

specify_tmpdir()
{
	[ -z "$partitions" ] && return 1

	ltp_partition="${partitions%% *}"
	mount_point=/fs/$(basename $ltp_partition)

	mkdir -p $mount_point/tmpdir || return
	tmpdir_opt="--tmp-dir $mount_point/tmpdir"

	return 0
}

create_single_test_file()
{
	local test=$1

	# hugetlb/hugeshmget02
	echo "$test" | grep -qE ".+/.+" && {
		local group=${test%%/*}                                                                                  # hugetlb
		local sub_test=${test##*/}                                                                               # hugeshmget02
		grep -E "^$sub_test " "$BENCHMARK_ROOT/ltp/runtest/$group" >$BENCHMARK_ROOT/ltp/runtest/temp_single_test # hugeshmget02 hugeshmget02 -i 10
	}
}

fixup_test()
{
	# group test: syscalls-05
	# single test of a group: syscalls-05/ioprio_set03
	local test=${1%%/*}

	case "$test" in
	cpuhotplug)
		mkdir -p /usr/src/linux/
		;;
	commands)
		fixup_kdir && {
			build_module "testcases/commands/insmod"
			build_module "testcases/commands/lsmod"
		}
		;;
	kernel_misc)
		fixup_kdir && {
			build_module "testcases/kernel/device-drivers/acpi"
			build_module "testcases/kernel/device-drivers/block/block_dev_kernel"
			build_module "testcases/kernel/device-drivers/pci/tpci_kernel"
			build_module "testcases/kernel/device-drivers/tbio/tbio_kernel"
			build_module "testcases/kernel/device-drivers/uaccess"
			build_fw_load_module
		}
		setup_aslr01_ld_preload
		;;
	fs_readonly-0*)
		[ -z "$fs" ] && exit
		[ -z "$partitions" ] && exit
		big_dev="${partitions%% *}"
		umount $big_dev
		big_dev_opt="LTP_BIG_DEV_FS_TYPE=$fs LTP_BIG_DEV=$big_dev"
		;;
	fs_ext4)
		[ -z "$partitions" ] && exit
		big_dev="${partitions%% *}"
		big_dev_opt="LTP_BIG_DEV=$big_dev"
		# match logic of is_excluded
		sed -i "s/\t/ /g" runtest/fs_ext4
		;;
	lvm.local-*)
		export LTPROOT=${PWD}
		export PATH="$PATH:$LTPROOT/testcases/bin"
		# Creates runtest/lvm.local with testcases for all locally supported FS types
		log_cmd testcases/bin/generate_lvm_runfile.sh
		# Creates 2 LVM volume groups and mounts logical volumes for all locally supported FS types
		log_cmd testcases/bin/prepare_lvm.sh

		# split test to avoid soft_timeout
		cd runtest || return
		$LKP_SRC/tools/split-tests lvm.local 2 lvm.local-
		cd - || return
		;;
	mm-oom | mm-min_free_kbytes)
		local pid_job="$(cat $TMP/run-job.pid)"
		echo 0 >/proc/$pid_job/oom_score_adj
		;;
	mm-00)
		[ -z "$partitions" ] && exit
		swap_partition="${partitions%% *}"
		mkswap $swap_partition 2>&1 || exit 1
		swapon $swap_partition
		;;
	tpm_tools)
		[ $USER ] || USER=root
		rm -rf /var/lib/opencryptoki/tpm/$USER
		cd tpm-emulater || return
		find . -depth -maxdepth 1 -type d -name "TPM_Emulator*" -exec rm -rf {} \;
		unzip "$(ls TPM_Emulator*.zip | head -1)"
		rsync -av "$(ls -l . | awk '/^d/ {print $NF}' | head -1)/" /
		cd ..
		killall tpmd >/dev/null 2>&1
		tpmd -f -d clear >/dev/null 2>&1 &
		killall tcsd >/dev/null 2>&1
		tcsd -e -f >/dev/null 2>&1 &
		sleep 5
		export LTPROOT=${PWD}
		export LTPBIN=$LTPROOT/testcases/bin
		export OWN_PWD="HELLO1"
		export NEW_OWN_PWD="HELLO2"
		export SRK_PWD="HELLO3"
		export NEW_SRK_PWD="HELLO4"
		export P11_SO_PWD="HELLO5"
		export NEW_P11_SO_PWD="HELLO6"
		export P11_USER_PWD="HELLO7"
		export NEW_P11_USER_PWD="HELLO8"
		;;
	ltp-aiodio.part[24]* | dio-0* | io)
		specify_tmpdir || exit
		;;
	syscalls-ipc-msgstress)
		# avoid soft_timeout by reducing the max number of message
		# queues to 10000(default is 32000)
		echo 10000 >/proc/sys/kernel/msgmni
		;;
	syscalls-0*)
		export LTP_TIMEOUT_MUL=5
		specify_tmpdir || exit

		relatime=$(mount | grep /tmp | grep relatime)
		noatime=$(mount | grep /tmp | grep noatime)
		if [ "$relatime" != "" ] || [ "$noatime" != "" ]; then
			mount -o remount,strictatime /tmp
		fi

		echo "#\$SystemLogSocketName /run/systemd/journal/syslog" >/etc/rsyslog.d/listen.conf
		systemctl restart rsyslog || exit
		[ -f /var/log/maillog ] || {
			touch /var/log/maillog && chmod 600 /var/log/maillog
		}
		[ -e /dev/log ] && rm /dev/log
		ln -s /run/systemd/journal/dev-log /dev/log

		fixup_kdir && {
			# rebuild dummy_del_mod*.ko
			build_module "testcases/kernel/syscalls/delete_module"
			build_module "testcases/kernel/syscalls/finit_module"
			build_module "testcases/kernel/syscalls/init_module"
		}
		;;
	net.ipv6)
		# dhcpd_tests/dnsmasq_tests start dhclient -6 right after creating a
		# veth pair, so the link-local address is still tentative (DAD not
		# finished) and dhclient fails with "Cannot assign requested address".
		# Disable DAD for interfaces created from now on.
		log_cmd sysctl -w net.ipv6.conf.default.accept_dad=0
		;;
	net.ipv6_lib)
		iface=$(ifconfig -s | awk '{print $1}' | grep ^eth | head -1)
		[ -n "$iface" ] && export LHOST_IFACES=$iface
		sed -i "1s/^/::1 ${HOSTNAME}\n/" /etc/hosts
		sed -i "1s/^/127.0.0.1 ${HOSTNAME}\n/" /etc/hosts
		;;
	net.rpc_tests)
		systemctl start openbsd-inetd || exit
		;;
	ima)
		# ima_violations requires auditd running to produce /var/log/audit/audit.log.
		# Disable space-based suspend in auditd.conf first: the ramdisk rootfs has
		# little free space and triggers the low-space action before the first event.
		sed -i -E 's/^(space_left_action).*/\1 = ignore/; s/^(admin_space_left_action).*/\1 = ignore/; s/^(disk_full_action).*/\1 = ignore/; s/^(disk_error_action).*/\1 = ignore/' /etc/audit/auditd.conf
		systemctl start auditd || exit

		# The default audit.rules leaves audit_enabled=0, silently dropping IMA
		# integrity-audit records. Enable it so records reach audit.log.
		auditctl -e 1 || exit

		# ima_measurements/ima_violations/ima_keys require an active IMA policy.
		# LTP_IMA_LOAD_POLICY=1 loads the built-in example policy via securityfs.
		export LTP_IMA_LOAD_POLICY=1

		# ima_kexec needs the vmlinuz of the running kernel. kirk forwards only
		# an allowlist of environment variables to a test, so IMA_KEXEC_IMAGE
		# exported here never reaches it; ima_kexec.sh falls back to
		# /boot/vmlinuz-$(uname -r), which a ramdisk rootfs does not have.
		# $BOOT_IMAGE (set by lkp-bootstrap from /proc/cmdline) or the job's
		# $kernel gives the server path, e.g.
		# /pkg/linux/<kconfig>/<compiler>/<sha>/vmlinuz-<ver>. The copy under
		# $CACHE_DIR exists only when the previous job kexec'ed into this one;
		# after a network boot the kernel was never cached, so download it.
		local boot_image="${BOOT_IMAGE:-$kernel}"
		if [[ -n "$boot_image" ]]; then
			local kernel_file="${CACHE_DIR:-/tmp/cache}/${boot_image#/}"
			if [[ ! -s "$kernel_file" ]]; then
				. $LKP_SRC/lib/http.sh
				http_get_newer "${boot_image#/}" "$kernel_file" || rm -f "$kernel_file"
			fi
			if [[ -s "$kernel_file" ]]; then
				mkdir -p /boot
				cp "$kernel_file" "/boot/vmlinuz-$(uname -r)"
			fi
		fi
		;;
	net_stress.appl-http)
		# HTTP_DOWNLOAD_DIR defaults to /var/www/html (set by tst_net.sh).
		# apache2 is installed (pkg/depends) so the directory exists and setup
		# passes, but the service is not started — curl then fails with
		# "Could not connect to server" on port 80.  Start it here.
		systemctl start apache2 || exit
		;;
	net_stress.appl-0*)
		[ -d /srv/ftp ] && export FTP_DOWNLOAD_DIR=/srv/ftp
		sed -i '/\/usr\/sbin\/named {/a\\/tmp\/** rw,' /etc/apparmor.d/usr.sbin.named || exit
		systemctl start bind9 || exit
		systemctl list-units | grep -wq apparmor.service && (systemctl reload-or-restart apparmor || exit)
		;;
	scsi_debug.part1-*)
		# fix 'Unable to make dir /test/growfiles/XXX' error
		mkdir -p /test/growfiles
		;;
	cve-03)
		# ioctl_sg01 (cve-2018-1000204 regression test) needs a usable
		# SCSI generic device; NVMe/virtio-only LKP hardware has none,
		# so provide one via the scsi_debug module.
		reload_module scsi_debug || exit 1
		;;
	kvm)
		# SKIP - /dev/kvm not available (errno: 2): kvm_intel isn't
		# loaded by default even when CONFIG_KVM/CONFIG_KVM_INTEL are
		# built. Mirrors fixup_kvm() in lib/tests/kselftests.sh.
		lsmod | grep -q 'kvm_intel' || modprobe kvm_intel
		;;
	tracing)
		export LTP_TIMEOUT_MUL=5
		;;
	esac
}

cleanup_ltp()
{
	# group test: syscalls-05
	# single test of a group: syscalls-05/ioprio_set03
	local test=${1%%/*}

	case "$test" in
	lvm.local-*)
		export LTPROOT=${PWD}
		export PATH="$PATH:$LTPROOT/testcases/bin"
		# remove LVM volume groups created by prepare_lvm.sh and release the associated loop devices
		log_cmd testcases/bin/cleanup_lvm.sh
		;;
	mm-oom | mm-min_free_kbytes)
		dmesg -C
		;;
	syscalls-0*)
		[ "$relatime" != "" ] && mount -o remount,relatime,user_xattr /tmp
		[ "$noatime" != "" ] && mount -o remount,noatime,user_xattr /tmp
		;;
	cve-03)
		modprobe -r scsi_debug 2>/dev/null
		;;
	kernel_misc)
		local aslr01_bin="$(get_benchmark_path)/testcases/bin/aslr01"
		[[ -f "$aslr01_bin.orig" ]] && mv "$aslr01_bin.orig" "$aslr01_bin"
		;;
	esac
}
