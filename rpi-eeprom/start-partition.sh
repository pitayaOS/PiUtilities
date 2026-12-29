# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=sh
#
# For rpi-eeprom-update and raspi-config: the partition that this Raspberry Pi started from, and files on it. They run as root, set HELPER and have die().
#
# FAT has no journal, macOS keeps what it has just written in its memory, and it follows symbolic links on FAT as well. So the partition is mounted where only root
# can go, a file gets its name only after it was read from the drive, for which the partition is mounted anew, and a link is never written through.

PARTITION=""
BOOTFS=""
WAS_MOUNTED=""

plist() { printf %s "${PLIST}" | plutil -extract "$1" raw -o - - 2> /dev/null; }

# Not by its name: a card or a stick can have one with the same name. It is an EFI partition of the drive with macOS, if the bootloader started from that kind of
# drive, and if there is no other drive of that kind which it could have been. There can be a second one that macOS has made, so all of them are given.
findStartPartitions() {
   PLIST="$(diskutil info -plist /)" || return 1
   STORE="$(plist APFSPhysicalStores.0.APFSPhysicalStore)" || return 1
   # A second store would be another drive.
   if plist APFSPhysicalStores.1.APFSPhysicalStore > /dev/null; then return 1; fi
   PLIST="$(diskutil info -plist "${STORE}")" || return 1
   DRIVE="$(plist ParentWholeDisk)" && BUS="$(plist BusProtocol)" || return 1
   case "$("${HELPER}" boot-mode)" in
      1) WANTED="Secure Digital" ;;
      4) WANTED="USB" ;;
      6) WANTED="PCI-Express" ;;
      *) return 1 ;;
   esac
   [ "${BUS}" = "${WANTED}" ] || return 1

   PLIST="$(diskutil list -plist physical)" || return 1
   DRIVES="$(index=0; while plist "WholeDisks.${index}"; do index=$((index + 1)); done)"
   for one in ${DRIVES}; do
      [ "${one}" != "${DRIVE}" ] || continue
      PLIST="$(diskutil info -plist "${one}")" || return 1
      [ "$(plist BusProtocol)" != "${BUS}" ] || return 1
   done

   PLIST="$(diskutil list -plist "${DRIVE}")" || return 1
   index=0
   while CONTENT="$(plist "AllDisksAndPartitions.0.Partitions.${index}.Content")"; do
      [ "${CONTENT}" != EFI ] || plist "AllDisksAndPartitions.0.Partitions.${index}.DeviceIdentifier"
      index=$((index + 1))
   done
}

# The one of them that has a config.txt. More than one, and it is not clear.
knowStartPartition() {
   [ -z "${PARTITION}" ] || return 0
   FOUND="$(findStartPartitions)" && [ -n "${FOUND}" ] || notClear
   if [ "$(printf '%s\n' "${FOUND}" | wc -l)" -gt 1 ]; then
      [ "$(id -u)" = "0" ] || die "* Must be run as root"
      WITH_CONFIG=""
      for PARTITION in ${FOUND}; do
         openPartition
         ! isPlain config.txt || WITH_CONFIG="${WITH_CONFIG}${WITH_CONFIG:+ }${PARTITION}"
         releaseBootFS
      done
      PARTITION=""
      case "${WITH_CONFIG}" in "" | *" "*) notClear ;; esac
      FOUND="${WITH_CONFIG}"
   fi
   PARTITION="${FOUND}"
}

notClear() {
   die "The partition that this Raspberry Pi started from was not found, or it is not clear which one it is. Nothing was changed."
}

mountPoint() {
   PLIST="$(diskutil info -plist "${PARTITION}")" && plist MountPoint
}

findBootFS() {
   [ -z "${BOOTFS}" ] || return 0
   [ "$(id -u)" = "0" ] || die "* Must be run as root"
   knowStartPartition
   openPartition
   isPlain config.txt || die "${PARTITION} has no config.txt, so it is not the partition that this Raspberry Pi starts from. Nothing was changed."
}

openPartition() {
   if [ -n "$(mountPoint)" ]; then
      diskutil quiet unmount "${PARTITION}" || die "${PARTITION} is in use. Close what has files open there, and try again. Nothing was changed."
      WAS_MOUNTED=1
   fi
   BOOTFS="$(mktemp -d)" || die "There is no place to mount ${PARTITION}. Nothing was changed."
   chmod 700 "${BOOTFS}"
   diskutil quiet mount nobrowse -mountPoint "${BOOTFS}" "${PARTITION}" || die "${PARTITION} could not be mounted. Nothing was changed."
}

releaseBootFS() {
   if [ -n "${BOOTFS}" ]; then
      cd /
      [ -z "$(mountPoint)" ] || umount "${BOOTFS}" 2> /dev/null || diskutil quiet unmount "${PARTITION}" || true
      rmdir "${BOOTFS}" 2> /dev/null || true
      BOOTFS=""
   fi
   if [ -n "${WAS_MOUNTED}" ]; then
      diskutil quiet mount "${PARTITION}" || true
      WAS_MOUNTED=""
   fi
}

# So that what is read next comes from the drive
remount() {
   sync
   umount "${BOOTFS}" 2> /dev/null || diskutil quiet unmount "${PARTITION}" || return 1
   diskutil quiet mount nobrowse -mountPoint "${BOOTFS}" "${PARTITION}"
}

isPlain() { [ -f "${BOOTFS}/$1" ] && ! [ -L "${BOOTFS}/$1" ]; }
isSame() { isPlain "$2" && cmp -s "$1" "${BOOTFS}/$2"; }

# Puts files on the partition: pairs of a file and its name there. All of them get their names, in this order, or none.
place() {
   # Neither a key nor the end of a connection stops it half way.
   trap '' INT TERM HUP
   SAVED="$(mktemp)" || return 1
   STATUS=1
   # Whether one of them has got its name: until then everything is as it was.
   HAS_BEGUN=""
   placeAll "$@" && STATUS=0
   rm -f "${SAVED}"
   return ${STATUS}
}

placeAll() {
   # The pairs, one in a line. No name here has a space in it, and neither has a folder of mktemp's.
   printf '%s %s\n' "$@" > "${SAVED}"
   while read -r from name; do
      # A link is taken away, and never written through.
      ! [ -L "${BOOTFS}/${name}" ] && rm -f "${BOOTFS}/${name}.new" && ! [ -e "${BOOTFS}/${name}.new" ] && cp -X "${from}" "${BOOTFS}/${name}.new" || { removeNew; return 1; }
   done < "${SAVED}"
   remount || return 1
   while read -r from name; do
      isSame "${from}" "${name}.new" || { removeNew; return 1; }
   done < "${SAVED}"
   HAS_BEGUN=1
   while read -r from name; do
      mv -f "${BOOTFS}/${name}.new" "${BOOTFS}/${name}" || return 1
   done < "${SAVED}"
   remount || return 1
   while read -r from name; do
      isSame "${from}" "${name}" || return 1
   done < "${SAVED}"
}

removeNew() {
   while read -r from name; do rm -f "${BOOTFS}/${name}.new"; done < "${SAVED}"
}

# One setting of config.txt: its name, and its value or nothing to take it out. Only the part that holds for every board is changed; every other line stays as it
# is and where it is. The old file stays beside it as config.txt.old.
changeConfigTxt() {
   findBootFS
   OLD_CONFIG="$(mktemp)" && NEW_CONFIG="$(mktemp)" && cp "${BOOTFS}/config.txt" "${OLD_CONFIG}" && [ -s "${OLD_CONFIG}" ] || die "config.txt could not be read. Nothing was changed."
   PART="$(awk -v key="$1" '{ sub(/\r$/, "") } /^\[/ { part = $0 } index($0, key "=") == 1 && part != "" && part !~ /^\[(all|none|pi[0-4].*|cm[0-4].*)\]$/ { print part; exit }' "${OLD_CONFIG}")"
   if [ -n "${PART}" ]; then
      rm -f "${OLD_CONFIG}" "${NEW_CONFIG}"
      die "config.txt has $1 in the part ${PART} as well, where it can count more. Change it there by hand. Nothing was changed."
   fi
   awk -v key="$1" -v value="$2" '
      BEGIN { all = 1 }
      { line = $0; sub(/\r$/, "", line) }
      line ~ /^\[/ { all = (line == "[all]") }
      index(line, key "=") == 1 && all { if (value != "" && !done) print key "=" value; done = 1; next }
      { print }
      END { if (value != "" && !done) { if (!all) print "[all]"; print key "=" value } }' "${OLD_CONFIG}" > "${NEW_CONFIG}"
   # Nothing else may be different.
   if ! [ -s "${NEW_CONFIG}" ] || [ "$(grep -v -e "^$1=" -e '^\[all\]' "${OLD_CONFIG}")" != "$(grep -v -e "^$1=" -e '^\[all\]' "${NEW_CONFIG}")" ]; then
      rm -f "${OLD_CONFIG}" "${NEW_CONFIG}"
      die "The new config.txt was not right. Nothing was changed."
   fi
   if cmp -s "${NEW_CONFIG}" "${OLD_CONFIG}" || place "${OLD_CONFIG}" config.txt.old "${NEW_CONFIG}" config.txt; then
      rm -f "${OLD_CONFIG}" "${NEW_CONFIG}"
      return 0
   fi
   # Without a whole config.txt the Pi does not start any more.
   remount || diskutil quiet mount nobrowse -mountPoint "${BOOTFS}" "${PARTITION}" || true
   if [ -z "$(mountPoint)" ]; then
      die "DO NOT RESTART before you have looked: ${PARTITION} could not be mounted again, so it is not known whether its config.txt is whole. ${OLD_CONFIG} is the old one."
   fi
   if ! isSame "${OLD_CONFIG}" config.txt; then
      rm -f "${BOOTFS}/config.txt"
      cp -X "${OLD_CONFIG}" "${BOOTFS}/config.txt" && remount || true
   fi
   if [ -n "$(mountPoint)" ] && isSame "${OLD_CONFIG}" config.txt; then
      rm -f "${BOOTFS}/config.txt.new" "${BOOTFS}/config.txt.old.new" "${OLD_CONFIG}" "${NEW_CONFIG}"
      die "config.txt could not be changed. The old one is there, and was read back."
   fi
   die "DO NOT RESTART. config.txt on ${PARTITION} is not whole, and without it this Raspberry Pi does not start. Copy ${OLD_CONFIG}, which is the old one, to config.txt on that partition."
}
