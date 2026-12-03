#!/bin/bash

. $LKP_SRC/lib/reproduce-log.sh
. $LKP_SRC/lib/debug.sh

check_add_user()
{
	[ "x$1" != "x" ] || return
	grep -q -w "$1" /etc/passwd && return

	useradd -m "$1"
}

create_virtual_disk()
{
	dd if=/dev/zero of=raw.img bs=1M count=$1 || return
	local MIXED_BLOCK
	[ "$fs" = btrfs ] && MIXED_BLOCK="-M"
	mkfs.$fs $MIXED_BLOCK raw.img || return
	losetup /dev/loop0 raw.img || return
	has_virtual_disk=true
}

# check whether the machine is partitioned already
is_disc_partitioned()
{
	# eg. if not partition yet, $partitions=/dev/vdb /dev/vdc /dev/vdd
	# otherwise, $partitions=/dev/sda5 /dev/sda6 /dev/sda7 /dev/sda8
	sed_result=$(echo "$partitions" | sed -n '/[0-9]$/p')
	[ -n "$sed_result" ]
}

fs2_is_cifs()
{
	echo $fs2 | grep -q -e cifs -e smb
}

is_fs2_tests()
{
	[ -n "$fs2" ]
}

cifs_version()
{
	case $fs2 in
	cifs)
		echo "1.0"
		;;
	smbv2)
		echo "2.0"
		;;
	smbv3)
		echo "3.0"
		;;
	default)
		die "unknow version"
		;;
	esac
}

setup_cifs_config()
{
	local cifs_server_path=${cifs_server_paths%% *}
	# use a distinct CIFS share for scratch so xfstests' check script does
	# not find SCRATCH_DEV already mounted at TEST_DIR and abort with
	# "SCRATCH_DEV is mounted but not on SCRATCH_MNT"
	local scratch_cifs_server_path=${cifs_server_paths##* }
	local FS_TEST_DIR=${mount_points%% *}
	# get the mount path from local cifs server path: //localhost/fs/sdb1 => /fs/sdb1
	local LOCAL_MOUNT_PATH="/${cifs_server_path#//*/}"

	# mount the first partition for the local cifs server, where it's the cifs backend
	log_cmd mount ${partitions%% *} ${LOCAL_MOUNT_PATH}

	log_cmd mkdir -p /$fs2/$FS_TEST_DIR
	log_eval export FSTYP=cifs
	log_eval export TEST_DEV=$cifs_server_path
	log_eval export TEST_DIR=/$fs2/$FS_TEST_DIR

	log_eval export SCRATCH_DEV_POOL=$scratch_cifs_server_path
	log_eval export SCRATCH_MNT=/fs/scratch
	log_cmd mkdir -p $SCRATCH_MNT

	log_eval export CIFS_MOUNT_OPTIONS=\"-ousername=root,password=pass,noperm,vers="$(cifs_version)",mfsymlinks,actimeo=0\"
}

setup_fs2_config()
{
	fs2_is_cifs || return 0

	setup_cifs_config
}

is_test_in_group()
{
	local test="$1"
	shift

	for group in "$@"; do
		_is_test_in_group "$test" "$group" && return
	done

	return 1
}

_is_test_in_group()
{
	# test: xfs-115 | ext4-group-00
	# group: xfs-no-xfs-bug-on-assert | ext4-logdev
	local test=$1
	local group=$2
	# Computed here (not at source time) since BENCHMARK_ROOT is only
	# exported by the caller after this file is sourced.
	local XFSTESTS_TESTS_DIR="$BENCHMARK_ROOT/xfstests/tests"

	# Check for an exact match. This handles cases where:
	# 1. The 'test' is actually a full group name (e.g. test="generic-dax" matches group="generic-dax")
	# 2. The 'group' argument is a specific test name (e.g. test="generic-470" matches group="generic-470")
	[[ "$test" =~ ^$group$ ]] && return

	# test_prefix: xfs | ext4
	# test_number: 115 | group-00
	local test_prefix=${test%%-*}
	local test_number=${test#*-}

	# group_prefix: xfs | ext4
	local group_prefix=${group%%-*}

	[[ "$test_prefix" != "$group_prefix" ]] && return 1

	local group_files=$(find "$XFSTESTS_TESTS_DIR/" -mindepth 1 -maxdepth 1 -type f -regex "^.+/$group$")
	[[ $group_files ]] || return

	grep -q -E "^$test_number$" $group_files
}

setup_partition_dev()
{
	local dev=${partitions#* }
	dev=${dev%% *}

	log_eval export "$1"="$dev"
}

setup_logwrites_dev()
{
	setup_partition_dev LOGWRITES_DEV
}

setup_scratch_logdev()
{
	setup_partition_dev SCRATCH_LOGDEV
}

setup_zoned_nullb()
{
	# mkfs.xfs on a single zoned device needs conventional zones for the
	# data section ("Data devices requires conventional zones").
	# The capacity parameter is gb (in GiB); "size" is not a null_blk
	# parameter, so it is ignored and the device defaults to 250 GiB, which
	# makes mkfs.xfs create ~64000 realtime groups that the 256 MiB data
	# section cannot hold inodes for.
	# memory_backed=1 is needed because null_blk discards writes by default
	# and reads back zeros, so mkfs.xfs finds every AG header corrupt
	# ("Metadata CRC error") and fails with ENOSPC.
	modprobe null_blk nr_devices=1 zoned=1 zone_size=4 zone_nr_conv=64 gb=1 memory_backed=1 || return 1
	log_eval export SCRATCH_DEV=/dev/nullb0
	has_zoned_nullb=true
}

teardown_zoned_nullb()
{
	umount /dev/nullb0 2>/dev/null || true
	modprobe -r null_blk
	has_zoned_nullb=false
}

# Return 0 if any test in $1 declares a zoned block device requirement via
# _require_zoned_device or _require_xfs_scratch_zoned, so that setup_zoned_nullb
# is called regardless of which xfs group the tests live in.
test_needs_zoned_nullb()
{
	local prefix="${1%%-*}"
	# Computed here (not at source time) since BENCHMARK_ROOT is only
	# exported by the caller after this file is sourced.
	local XFSTESTS_TESTS_DIR="$BENCHMARK_ROOT/xfstests/tests"
	local group_file="$XFSTESTS_TESTS_DIR/$1"

	if [[ -f "$group_file" ]]; then
		sed "s|.*|$XFSTESTS_TESTS_DIR/$prefix/&|" "$group_file" |
			xargs grep -qlE '_require_zoned_device|_require_xfs_scratch_zoned' 2>/dev/null
	else
		grep -qlE '_require_zoned_device|_require_xfs_scratch_zoned' \
			"$XFSTESTS_TESTS_DIR/$prefix/${1#*-}" 2>/dev/null
	fi
}

# Return 0 if any test in $1 declares a log-writes requirement via
# _require_log_writes (or its _sized/_dax_mountopt variants), so that
# setup_logwrites_dev is called regardless of which group the tests live
# in. generic/455 calls _require_log_writes but ALSO internally calls
# _require_metadata_journaling, so PKGBUILD's substring-based collect()
# sweeps it into a generic-metadata-journaling-NN split bucket alongside
# unrelated tests; is_test_in_group "$test" "generic-log-writes" alone
# cannot see across that split-bucket boundary.
test_needs_logwrites_dev()
{
	local prefix="${1%%-*}"
	# Computed here (not at source time) since BENCHMARK_ROOT is only
	# exported by the caller after this file is sourced.
	local XFSTESTS_TESTS_DIR="$BENCHMARK_ROOT/xfstests/tests"
	local group_file="$XFSTESTS_TESTS_DIR/$1"

	if [[ -f "$group_file" ]]; then
		sed "s|.*|$XFSTESTS_TESTS_DIR/$prefix/&|" "$group_file" |
			xargs grep -qlE '_require_log_writes' 2>/dev/null
	else
		grep -qlE '_require_log_writes' \
			"$XFSTESTS_TESTS_DIR/$prefix/${1#*-}" 2>/dev/null
	fi
}

# True if $test either belongs to a known log-writes group, or its own
# underlying test script requires log-writes support (see the note above
# test_needs_logwrites_dev for why the group-name check alone is not enough).
requires_logwrites_dev()
{
	is_test_in_group "$test" "btrfs-log-writes" "generic-log-writes" ||
		test_needs_logwrites_dev "$test"
}

# True if $test's xfs mkfs should default to reflink=1: either it belongs
# to a generic-group-NN batch, or it has enough partitions and belongs to
# a log-writes group.
requires_reflink_mkfs()
{
	is_test_in_group "$test" "generic-group-[0-9]*" && return

	[[ "$nr_partitions" -ge 3 ]] && is_test_in_group "$test" "btrfs-log-writes" "generic-log-writes"
}

setup_mkfs_options()
{
	local mkfs_options=""
	# Computed here (not at source time) since BENCHMARK_ROOT is only
	# exported by the caller after this file is sourced.
	local XFSTESTS_TESTS_DIR="$BENCHMARK_ROOT/xfstests/tests"

	case "$fs" in
	f2fs)
		mkfs_options="-f"
		;;
	xfs)
		if is_test_in_group "xfs-016" "$test"; then
			# xfs/016's _init() requires logsunit==0 from the mkfs
			# it runs internally, else it _notruns with "Cannot run
			# this test using log MKFS_OPTIONS specified". On a
			# device whose reported physical sector size is above
			# 512 bytes, mkfs.xfs defaults an internal v2 log with
			# no data stripe alignment to logsunit=1, not 0 (see
			# calc_stripe_factors() in xfsprogs' mkfs/xfs_mkfs.c).
			# Forcing the sector size to 512 keeps mkfs.xfs's log
			# sector size at the XLOG_HEADER_SIZE boundary, so that
			# fallback is never taken and logsunit stays 0.
			mkfs_options="-dsectsize=512"
		elif is_test_in_group "$test" "xfs-projid16bit"; then
			mkfs_options="-mcrc=0"
		elif is_test_in_group "$test" "generic-dax"; then
			# new version of mkfs.xfs set reflink=1 as default and conflict with DAX mount
			# need to set reflink=0 manually
			mkfs_options="-mreflink=0"
		elif requires_reflink_mkfs; then
			mkfs_options="-mreflink=1"
		else
			# this doesn't apply to xfs-realtime-scratch-reflink
			#	reflink not supported with realtime devices
			is_test_in_group "$test" "xfs-scratch-reflink.*" "generic-scratch-reflink.*" && mkfs_options+="-mreflink=1 "

			is_test_in_group "$test" "xfs-scratch-rmapbt" "xfs-scratch-reflink-scratch-rmapbt" && mkfs_options+="-mrmapbt=1 "
		fi
		;;
	ext4)
		if is_test_in_group "generic-693" "$test"; then
			mkfs_options="-O encrypt"
		fi
		;;
	udf)
		# generic/495 requires the swap file allocation unit to match
		# PAGE_SIZE, but UDF's default block size doesn't, so the test
		# is always [not run]. Scope via is_test_in_group (matching the
		# same pattern used above for ext4/generic-693) so this also
		# takes effect when generic/495 runs as part of a
		# generic-group-NN batch, not just a standalone invocation.
		# Verified on real hardware that forcing this for the whole
		# generic-group-49 batch does not change results for sibling
		# tests 490-494/496-499.
		if is_test_in_group "generic-495" "$test"; then
			mkfs_options="-b $(getconf PAGE_SIZE)"
		fi
		;;
	btrfs)
		# mkfs.btrfs refuses to overwrite a device that already carries
		# a recognized filesystem unless -f is given. Several tests call
		# _scratch_mkfs()/_scratch_mkfs_sized() more than once against
		# the same scratch device within a single test (e.g. btrfs/007's
		# send/receive workout), so without a default force flag the
		# second call fails with:
		#   ERROR: <dev> appears to contain an existing filesystem (type=btrfs)
		#   ERROR: use the -f option to force overwrite of <dev>
		mkfs_options="-f"

		# Disable block-group-tree if any test in this group requires its absence.
		# mkfs.btrfs enables block-group-tree by default; _require_btrfs_no_block_group_tree
		# skips the test when BLOCK_GROUP_TREE is present in the superblock.
		local group_file="$XFSTESTS_TESTS_DIR/$test"
		if [[ -f "$group_file" ]]; then
			sed "s|.*|$XFSTESTS_TESTS_DIR/${test%%-*}/&|" "$group_file" |
				xargs grep -qlF '_require_btrfs_no_block_group_tree' 2>/dev/null &&
				mkfs_options+=" -O ^block-group-tree"
		fi
		;;
	esac

	[[ $mkfs_options ]] || return 0

	local force_flag="-f"
	[[ "$fs" == "ext4" ]] && force_flag="-F"
	# mkfs.udf has no force/overwrite flag.
	[[ "$fs" == "udf" ]] && force_flag=""

	mkfs.$fs $force_flag $mkfs_options $TEST_DEV || die "mkfs.$fs $TEST_DEV failed"
	log_eval export MKFS_OPTIONS="\"$mkfs_options\""
}

setup_external_log_dev()
{
	local size=$1
	local dev_var=${2:-SCRATCH_LOGDEV}
	local target_dev

	if is_disc_partitioned; then
		create_virtual_disk "$size" || {
			echo "fail to create a virtual disk for log" 1>&2
			return 1
		}
		log_eval export "$dev_var"="/dev/loop0"
	else
		# If variable is already set (like SCRATCH_LOGDEV in calling scope), use it
		if [[ -n "${!dev_var}" ]]; then
			target_dev="${!dev_var}"
		elif [[ "$dev_var" == "SCRATCH_DEV" ]]; then
			target_dev=$SCRATCH_DEV
		else
			# Default to getting the 2nd partition (partitions format: "sda1 sda2 ...")
			target_dev=${partitions#* }
			target_dev=${target_dev%% *}
		fi

		local fdisk_size="+$size"
		[[ "$size" =~ ^[0-9]+$ ]] && fdisk_size="+${size}M"

		printf "n\np\n1\n\n%s\nw\n" "$fdisk_size" | fdisk "$target_dev"
		log_eval export "$dev_var"="${target_dev}1"
	fi
}

setup_logdev_config()
{
	if is_test_in_group "xfs-083" "$test" || is_test_in_group "xfs-275" "$test"; then
		# create a 100M partition for log, avoid
		# log size 67108864 blocks too large, maximum size is 1048576 blocks
		# if had partition already, create a virtual disk for log
		setup_external_log_dev 100
	elif is_test_in_group "$test" "ext4-logdev"; then
		setup_external_log_dev 100
		log_eval export USE_EXTERNAL="yes"
	elif is_test_in_group "$test" "generic-logdev" "xfs-logdev"; then
		setup_external_log_dev 100
	elif is_test_in_group "$test" "generic-scratch-shutdown-metadata-journaling"; then
		# Filesystem must be larger than 300MB
		setup_external_log_dev 350
	elif is_test_in_group "generic-387" "$test"; then
		[[ -n "$SCRATCH_DEV_POOL" ]] && {
			SCRATCH_DEV=${SCRATCH_DEV_POOL##* }
			log_eval unset SCRATCH_DEV_POOL
		}
		setup_external_log_dev 1024 SCRATCH_DEV
	fi
}

setup_fs_config()
{
	log_eval export TEST_DIR=${mount_points%% *}
	log_eval export TEST_DEV=${partitions%% *}

	# f2fs needs this to prevent mount failure
	log_eval export FSTYP=$fs
	log_eval export SCRATCH_MNT=/fs/scratch

	log_cmd mkdir $SCRATCH_MNT -p

	# generic/339     udf_test not installed, please download and build the Philips
	# UDF Verification Software from http://www.extra.research.philips.com/udf/.
	# Then copy the udf_test binary to /lkp/benchmarks/xfstests/src/.
	# If you do not wish to run udf_test then set environment variable DISABLE_UDF_TEST
	# to 1.
	[[ "$fs" == "udf" ]] && log_eval export DISABLE_UDF_TEST=1

	if [[ "$fs" == "btrfs" ]] && [[ "$nr_partitions" -ge 4 ]]; then
		log_eval export SCRATCH_DEV_POOL=\"${partitions#* }\"
	else
		log_eval export SCRATCH_DEV=${partitions##* }
	fi

	## We could use the "pack-deps" job to generate the relevant dependency package with cgz format,
	## but sometimes the dependency package have a different layout with the original package.
	## For examle:
	## 1)the command "btrfs" under directory /sbin  in original rootfs.
	## 2)the command "btrfs" under directory /bin  in dependency packages.
	## this will result in the newer btrfs command can't override the original btrfs command,
	## moreover, /bin behind with /sbin directory in the default "PATH" environment.
	## so we need to adjust the "PATH" search order.
	export PATH="/bin/":$PATH

	if [[ "$fs" == "xfs" ]] && [[ "$nr_partitions" -ge 3 ]]; then
		setup_scratch_logdev
	fi

	[[ "${test%%-*}" == "xfs" ]] && {
		log_eval export SCRATCH_XFS_LIST_METADATA_FIELDS=u3.sfdir3.hdr.parent.i4
		log_eval export SCRATCH_XFS_LIST_FUZZ_VERBS=random
	}

	is_test_in_group "$test" "generic-no-xfs-bug-on-assert" "xfs-no-xfs-bug-on-assert" && {
		[[ -f /sys/fs/xfs/debug/bug_on_assert ]] && echo 0 >/sys/fs/xfs/debug/bug_on_assert
	}

	is_test_in_group "xfs-437" "$test" && {
		echo "LC_ALL=en_US.UTF-8" >>/etc/environment
		echo "en_US.UTF-8 UTF-8" >>/etc/locale.gen
		echo "LANG=en_US.UTF-8" >/etc/locale.conf
		locale-gen en_US.UTF-8
		log_eval export WORKAREA="$BENCHMARK_ROOT/xfstests/src/xfsprogs-dev"
	}

	# xfs-realtime xfs-realtime-scratch-rmapbt xfs-realtime-scratch-reflink
	is_test_in_group "$test" "xfs-realtime.*" && {
		log_eval export USE_EXTERNAL="yes"
		log_eval export SCRATCH_RTDEV="$SCRATCH_LOGDEV"
		log_eval unset SCRATCH_LOGDEV
	}

	setup_mkfs_options
	setup_logdev_config

	# need at least 3 partitions for TEST_DEV, SCRATCH_DEV and LOGWRITES_DEV
	if requires_logwrites_dev && [[ "$nr_partitions" -ge 3 ]]; then
		setup_logwrites_dev

		[[ "$fs" == "btrfs" ]] && [[ -n "$SCRATCH_DEV_POOL" ]] && {
			log_eval export SCRATCH_DEV=${SCRATCH_DEV_POOL##* }
			log_eval unset SCRATCH_DEV_POOL
		}
	fi

	if is_test_in_group "generic-470" "$test"; then
		setup_logwrites_dev

		[[ "$fs" == "xfs" ]] && unset MKFS_OPTIONS
	fi

	if is_test_in_group "$test" "generic-dax" && [[ "$nr_partitions" -ge 3 ]]; then
		log_eval export MOUNT_OPTIONS=\"-o dax\"
	fi
	# For test groups containing zoned xfstests, override SCRATCH_DEV with a
	# software-emulated null_blk zoned device so those tests run rather than
	# [not run].  Requires BLK_DEV_NULL_BLK=m; falls back gracefully if the
	# module is unavailable.
	# Skipped with an external realtime device (xfs-realtime groups): that is
	# a plain partition, and mkfs.xfs on a zoned data device then fails
	# resetting zones of the non-zoned rtdev (-ENOTTY).
	if [[ "$fs" == "xfs" && -z "$SCRATCH_RTDEV" ]] && test_needs_zoned_nullb "$test"; then
		setup_zoned_nullb || echo "WARNING: null_blk zoned setup failed; xfs zoned tests will [not run]" >&2
	fi
	return 0
}

set_env()
{
	# "fsgqa" user is required in some of xfstests, thus check if such user
	# has already been added. If not, add "fsgqa" user.
	check_add_user "fsgqa"
	check_add_user "123456-fsgqa"
	check_add_user "fsgqa2"

	umount $mount_points

	# clear filesystem in partition
	for dev in ${partitions#* }; do
		dd if=/dev/zero bs=512 count=512 of=$dev
	done

	if is_fs2_tests; then
		setup_fs2_config
	else
		setup_fs_config
	fi
}

run_cifs_tests()
{
	log_cmd ./check $exclude_file $all_tests
}

run_smbv2_tests()
{
	# generic/751 stress-writes large folios via fio (numjobs=nproc)
	# against a local smbd; the combined footprint OOMs a standard cifs
	# testbox. Only jobs/xfstests/xfstests-cifs-largemem.yaml, which
	# requests it by its own name and is allotted to a host with enough
	# RAM, should run it; exclude it everywhere else (e.g. when it's
	# only reached through xfstests-cifs.yaml's generic-group-75 bucket).
	[[ "$test" == "generic-751" ]] ||
		echo "generic/751" >>tests/exclude/smbv2
	# generic/755 checks that ctime updates when a hardlink is removed;
	# Samba derives ctime from mtime and never updates it on unlink, so
	# this always fails against a Samba server regardless of client fix
	echo "generic/755" >>tests/exclude/smbv2
	# generic/478 runs over an hour
	echo "generic/478" >>tests/exclude/smbv2
	# generic/311 requires $SCRATCH_DEV to be a block device, which a
	# CIFS share never is, so it always reports [not run]
	echo "generic/311" >>tests/exclude/smbv2
	# generic/484 also requires $SCRATCH_DEV to be a block device
	echo "generic/484" >>tests/exclude/smbv2
	# generic/067 also requires $SCRATCH_DEV to be a block device
	echo "generic/067" >>tests/exclude/smbv2
	# generic/131 and generic/571 call _require_test_fcntl_advisory_locks,
	# which [not run]s on a cifs mount that has "nounix" in /proc/mounts
	# and no "nobrl". SMB 2.0+ has no unix extensions, so they can never
	# run here.
	echo "generic/131" >>tests/exclude/smbv2
	echo "generic/571" >>tests/exclude/smbv2
	# generic/366 needs statx() to report the direct I/O alignment
	# (STATX_DIOALIGN); the cifs client does not, so it always [not run]
	# with "512 byte dio alignment required"
	echo "generic/366" >>tests/exclude/smbv2
	log_cmd ./check -E tests/exclude/smbv2 $exclude_file $all_tests
}

run_smbv3_tests()
{
	# generic/751 stress-writes large folios via fio (numjobs=nproc)
	# against a local smbd; the combined footprint OOMs a standard cifs
	# testbox. Only jobs/xfstests/xfstests-cifs-largemem.yaml, which
	# requests it by its own name and is allotted to a host with enough
	# RAM, should run it; exclude it everywhere else (e.g. when it's
	# only reached through xfstests-cifs.yaml's generic-group-75 bucket).
	[[ "$test" == "generic-751" ]] ||
		echo "generic/751" >>tests/exclude/smbv3
	# generic/478 runs over an hour
	echo "generic/478" >>tests/exclude/smbv3
	# generic/311 requires $SCRATCH_DEV to be a block device, which a
	# CIFS share never is, so it always reports [not run]
	echo "generic/311" >>tests/exclude/smbv3
	# generic/484 also requires $SCRATCH_DEV to be a block device
	echo "generic/484" >>tests/exclude/smbv3
	# generic/067 also requires $SCRATCH_DEV to be a block device
	echo "generic/067" >>tests/exclude/smbv3
	# generic/131 and generic/571 call _require_test_fcntl_advisory_locks,
	# which [not run]s on a cifs mount that has "nounix" in /proc/mounts
	# and no "nobrl". SMB 2.0+ has no unix extensions, so they can never
	# run here.
	echo "generic/131" >>tests/exclude/smbv3
	echo "generic/571" >>tests/exclude/smbv3
	# generic/366 needs statx() to report the direct I/O alignment
	# (STATX_DIOALIGN); the cifs client does not, so it always [not run]
	# with "512 byte dio alignment required"
	echo "generic/366" >>tests/exclude/smbv3
	# generic/013 caused last_state: OOM
	echo "generic/013" >>tests/exclude/smbv3
	log_cmd ./check -E tests/exclude/smbv3 $exclude_file $all_tests
}

run_fs_tests()
{
	# generic/470 requires MAP_SYNC which is not supported on ext2
	[[ "$fs" == "ext2" ]] && echo "generic/470" >>tests/exclude/ext2

	# generic/781 tests zoned block device filesystems via zloop;
	# ext4 has no zoned block device support, so _try_mkfs_dev always fails.
	[[ "$fs" == "ext4" ]] && echo "generic/781" >>tests/exclude/ext4

	# generic/781 formats the zloop device with the same MKFS_OPTIONS as
	# the regular scratch device; mkfs.f2fs refuses a host-managed zoned
	# device without -m ("zoned block device feature is required"), and -m
	# cannot be set for the non-zoned scratch device, so it always [not run].
	[[ "$fs" == "f2fs" ]] && echo "generic/781" >>tests/exclude/f2fs

	# generic/781 formats the zloop device with the regular scratch
	# device's mkfs; mkudffs cannot write to a zoned device (it fails
	# with "Synchronization to device failed"), so it always [not run].
	[[ "$fs" == "udf" ]] && echo "generic/781" >>tests/exclude/udf

	# generic/781 formats the zloop device with the scratch MKFS_OPTIONS;
	# mkfs.xfs rejects -mreflink=1 on a zoned device ("reflink not
	# supported on realtime devices with zoned mode specified"), so it
	# always [not run] when the batch sets reflink=1.
	[[ "$fs" == "xfs" && "$MKFS_OPTIONS" == *reflink=1* ]] && echo "generic/781" >>tests/exclude/xfs

	# xfs/022-025 call _require_tape, which needs a real (or SCSI-emulated)
	# tape device; no LKP host has one, so these always [not run].
	if [[ "$fs" == "xfs" ]]; then
		{
			echo "xfs/022"
			echo "xfs/023"
			echo "xfs/024"
			echo "xfs/025"
		} >>tests/exclude/xfs
	fi

	# generic/299 sizes its test file to the whole scratch device and
	# repeatedly falloc/truncates it while AIO/DIO fio runs concurrently;
	# on btrfs this COW-heavy fallocate pattern is far slower than on
	# ext2/ext4/xfs/f2fs/udf and reliably blows even the 4x soft-timeout
	# retry budget.
	[[ "$fs" == "btrfs" ]] && echo "generic/299" >>tests/exclude/btrfs

	# generic/525 truncates a file to 2^63-1 bytes and _notruns when that
	# fails; ext4 and f2fs cap the file size far below that (ftruncate
	# returns EFBIG), so it always [not run].
	[[ "$fs" == "ext4" ]] && echo "generic/525" >>tests/exclude/ext4
	[[ "$fs" == "f2fs" ]] && echo "generic/525" >>tests/exclude/f2fs

	[[ -s tests/exclude/$fs ]] && exclude_file="-E tests/exclude/$fs"
	log_cmd ./check $exclude_file $all_tests
}

run_fs2_tests()
{
	fs2_is_cifs && run_"$fs2"_tests
}

run_test()
{
	## Currently, we support the following several format's test item.
	## Not-run, out-mismatch files are hard to maintain and do not use in the test, so remove them.
	## With "generic" testcase as an example:
	## - generic-all
	## - generic-127
	## - generic-quick/mid/slow1/slow2
	## - generic-new

	local all_tests
	local all_tests_cmd
	# Computed here (not at source time) since BENCHMARK_ROOT is only
	# exported by the caller after this file is sourced.
	local XFSTESTS_TESTS_DIR="$BENCHMARK_ROOT/xfstests/tests"

	if [[ "${test#*-}" == "all" ]]; then
		all_tests_cmd="cd tests && ls ${test%-*}/[0-9][0-9][0-9]"
	elif [[ "${test#*-}" == "new" ]]; then
		all_tests_cmd="cd tests && sed \"s:^:${test%-*}/:\" $test"
	elif [[ "${test%[a-z4]-[0-9][0-9][0-9]}" != "$test" ]]; then
		all_tests_cmd="echo ${test%-*}/${test#*-}"
	elif [[ "${test%-*}" == "$fs" ]]; then
		all_tests_cmd="sed \"s:^:${test%%-*}/:\" $XFSTESTS_TESTS_DIR/$test"
	elif [[ "${test#*-}" != "$test" ]]; then
		all_tests_cmd="sed \"s:^:${test%%-*}/:\" $XFSTESTS_TESTS_DIR/$test"
	else
		# Now rename $test-broken to $test-ignore wihch is easier to understand.
		all_tests_cmd="cd tests && ls $test/[0-9][0-9][0-9]"
	fi

	log_echo $all_tests_cmd
	all_tests=$(eval "$all_tests_cmd")

	[[ "${test#*-}" == "all" ]] || [[ -n "$all_tests" ]] || {
		echo "no test found"
		return 1
	}

	if is_fs2_tests; then
		run_fs2_tests
	else
		run_fs_tests
	fi

	return 0
}
