#!/bin/sh

# Copyright (c) 2025-2026 EDGEMTech SA
#
# Trigger filesystem:fs_init_storage. bitbake itself runs unprivileged
# — the recipe internally invokes losetup/fdisk/parted/mkfs via
# `sudo -n` against the timestamp opened here.

# Release banner, once per invocation (see scripts/common/banner.sh).
. "$(cd "$(dirname "$(command -v -- "$0")")" && pwd)/common/banner.sh"

progname=$(basename "$0")

pr_usage()
{
	printf "Infrabase storage initialisation\n\n"
	printf "Usage: %s [-h] [-l <layout>] [-f]\n" "$progname"
}

pr_help()
{
	printf "\nPartition and format the storage for this platform.\n"
	printf "\nAvailable options:\n"
	printf "    -h              Print this help\n"
	printf "    -l <layout>     Partition layout, overriding the one this\n"
	printf "                    configuration would derive:\n"
	printf "\n"
	printf "                      rootfs   p1 boot (FAT) + p2 rootfs (ext4).\n"
	printf "                               What every Linux capsule and every\n"
	printf "                               bare BSP expects.\n"
	printf "                      ab       p1 boot (FAT) + p2 and p3, two raw\n"
	printf "                               slots. What a bootloader picking an\n"
	printf "                               image out of a slot expects.\n"
	printf "\n"
	printf "                    Without -l the layout is derived from the boot\n"
	printf "                    chain, which means it follows whatever the last\n"
	printf "                    build.sh left in build/conf/bblayers.conf — the\n"
	printf "                    reason this flag exists.\n"
	printf "    -f              Re-partition even if an image already exists.\n"
	printf "                    An image is never converted in place, so this\n"
	printf "                    deletes it (and the symlink beside it) first.\n"
	printf "\nExamples:\n\n"
	printf "%s                  Layout derived from the current configuration\n" "$progname"
	printf "%s -l ab            Two raw slots, whatever the configuration says\n" "$progname"
	printf "%s -f -l rootfs     Throw away the current image and redo it\n" "$progname"
}

layout=''
force=0

while getopts "hl:f" o; do
	case "$o" in
		h)  pr_usage; pr_help; exit ;;
		l)  layout="$OPTARG" ;;
		f)  force=1 ;;
		*)  pr_usage; exit 1 ;;
	esac
done
shift $((OPTIND - 1))

# Checked here as well as in the recipe: a typo should cost a second, not
# a sudo prompt followed by a bitbake parse.
case "$layout" in
	''|rootfs|ab) ;;
	*)
		printf 'Error: unknown layout "%s" (expected "rootfs" or "ab")\n\n' \
			"$layout" >&2
		pr_usage
		exit 1
		;;
esac

# Resolve project root from this script's own location, cd there, and
# source env.sh — prompting the user first if the parent shell points
# at a different tree. See scripts/common/setup_env.sh for details.
. "$(cd "$(dirname "$(command -v -- "$0")")" && pwd)/common/setup_env.sh"
. ./scripts/common/sudo_session.sh

# local.conf then site.conf, last assignment wins, as st.sh reads it: both
# have to name the same image.

_plat=$(cat "$BUILDDIR/conf/local.conf" "$BUILDDIR/conf/site.conf" 2>/dev/null \
	| grep -E "^IB_PLATFORM[[:space:]]*[?:]?=" \
	| grep -v "^IB_PLATFORM:" | tail -1 | sed -n 's/.*"\([^"]*\)".*/\1/p')
_img="$IB_ROOT_DIR/filesystem/work/sdcard.img.$_plat"
_link="$IB_ROOT_DIR/filesystem/sdcard.img.$_plat"

# Deleting an image in use does not stop its user: a running guest keeps
# writing to the unlinked file and loses it all when it exits, a mount or a
# loop device keeps the old partitions. Refuse instead.

image_busy()
{
	_real=$(readlink -f "$1")
	_pids=$(find /proc/[0-9]*/fd -lname "$_real" 2>/dev/null \
		| cut -d/ -f3 | sort -u | paste -sd, -)
	_mnt=''
	for _p in p1 p2; do
		mountpoint -q "$IB_ROOT_DIR/filesystem/work/$_p" 2>/dev/null \
			&& _mnt="$_mnt $IB_ROOT_DIR/filesystem/work/$_p"
	done
	_loops=$(losetup --noheadings --output NAME --associated "$_real" \
		2>/dev/null | paste -sd' ' -)

	test -z "$_pids$_mnt$_loops" && return 1

	printf 'Error: %s is in use, not removed:\n' "$1" >&2
	if test -n "$_pids"; then
		printf '       open by (quit a QEMU guest with Ctrl-A x):\n' >&2
		ps -o pid=,args= -p "$_pids" | cut -c1-100 | sed 's/^/       /' >&2
	fi
	test -n "$_mnt" && printf '       mounted at%s (./scripts/umount.sh)\n' "$_mnt" >&2
	test -n "$_loops" && printf '       attached to %s\n' "$_loops" >&2
	return 0
}

# An image is never re-partitioned: fs_init_storage only runs when there
# is none, so without -f a second invocation silently does nothing and
# the caller is left believing the layout changed.
if test -f "$_img"; then
	if test "$force" = "1"; then
		image_busy "$_img" && exit 1
		printf '[infrabase] removing the existing %s image\n' "$_plat"
		rm -f "$_img" "$_link"
	else
		printf 'Error: %s already exists.\n' "$_img" >&2
		printf '       An image is never re-partitioned in place. Use -f to\n' >&2
		printf '       delete it and start again — everything on it is lost.\n' >&2
		exit 1
	fi
fi

sudo_session_start || exit 1

# The layout reaches the recipe through the environment, which env.sh
# names in BB_ENV_PASSTHROUGH_ADDITIONS. It wins over the ?= default in
# fs_arm_common.bbclass, which is what makes this an override rather than
# a suggestion.
if test -n "$layout"; then
	printf '[infrabase] partition layout: %s (-l)\n' "$layout"
	IB_PARTITION_LAYOUT="$layout"
	export IB_PARTITION_LAYOUT
fi

cd "$BUILDDIR"
./bitbake/bin/bitbake filesystem -c fs_init_storage
