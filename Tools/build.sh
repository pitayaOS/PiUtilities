#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
# Builds into build/, signed for this Mac only ("ad hoc").
#
#   Tools/build.sh                 everything, Release: the app, the commands, the libraries, and the Python packages in build/wheels
#   Tools/build.sh test            every unit test; the bundles run side by side
#   Tools/build.sh test vcgencmd   one bundle: PiHeader, PiPins, pinctrl, i2cdetect, pigpiod, PiKit, vcgencmd, raspi-config-helper, PiSettings or python
#   Tools/build.sh snapshots <folder>   pictures of pitayaOS Settings in seven states of the board
set -euo pipefail
# macOS's own nm, grep and sed first: others of the same name, for example from Homebrew, may answer differently.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")/.."
common=(-project pitayaOS-Settings.xcodeproj -scheme "All Tools" -destination "platform=macOS,arch=arm64")
# A folder for each configuration, so that a release build and the tests can run at the same time.
data=build/DerivedData
mkdir -p build/logs
# Builds from before the project got its present name
for old in build/DerivedData build/ReleaseData; do [ ! -d "$old/Build/Intermediates.noindex/PiUtilities.build" ] || rm -rf "$old"; done

# Shows the compiler's messages without its command lines; the whole log is in build/logs.
quietly() {
    local log="build/logs/$1.log"; shift
    if ! xcodebuild "${common[@]}" -derivedDataPath "$data" "$@" > "$log" 2>&1; then
        grep -E 'error:|✘|failed' "$log" | sort -u | head -40 || true
        echo "failed: see $log"
        return 1
    fi
    grep -E '(^|[^a-z])warning: ' "$log" | sort -u | head -20 || true
}

if [ "${1:-}" = snapshots ]; then
    folder="$(mkdir -p "$2" && cd "$2" && pwd)"
    quietly build-for-testing -configuration Debug build-for-testing
    jobs=()
    for state in normal undervoltage overheated withoutFirmware withoutFan withoutDrivers anotherMac; do
        SNAPSHOTS="$folder" SNAPSHOT_STATE="$state" perl -e 'alarm 90; exec @ARGV or die' xcrun xctest build/DerivedData/Build/Products/Debug/PiSettingsTests.xctest \
            > "build/logs/snapshots-$state.log" 2>&1 &
        jobs+=($!)
    done
    failed=0
    for job in "${jobs[@]}"; do wait "$job" || failed=1; done
    [ "$(find "$folder" -name '*.png' | wc -l)" -gt 0 ] || failed=1
    [ "$failed" = 0 ] || echo "failed: see build/logs/snapshots-*.log"
    exit "$failed"
fi

# With the hardened runtime macOS lets an app load only libraries that the same team has signed, or Apple. "Ad hoc" is no team, not even the same one twice.
can_load_its_libraries() {
    local team library
    [[ "$(codesign -dv "$1" 2>&1)" =~ flags=[^\ ]*(runtime|library-validation) ]] || return 0
    team="$(codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [ -n "$team" ] && [ "$team" != "not set" ] || return 1
    for library in "$1/Contents/Frameworks/"*; do
        [ "$(codesign -dv "$library" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$team" ] || return 1
    done
}

if [ "${1:-}" != test ]; then
    data=build/ReleaseData
    # Xcode doesn't always see that the parts inside the app have changed, and would leave the old ones there.
    rm -rf "build/ReleaseData/Build/Products/Release/pitayaOS Settings.app"
    quietly release -configuration Release build
    products="$data/Build/Products/Release"
    widgets="$products/pitayaOS Settings.app/Contents/PlugIns/PiSettingsWidgets.appex"
    inside="$products/pitayaOS Settings.app/Contents/Frameworks"
    Tools/check_instructions.py "$inside/libPiHeader.dylib" "$inside/PiPins.framework/PiPins" "$products/vcgencmd" "$products/raspi-config-helper" "$products/pinctrl" "$products/i2cdetect" "$products/pigpiod" "$products/pitayaOS Settings.app/Contents/MacOS/pitayaOS Settings" "$widgets/Contents/MacOS/PiSettingsWidgets" "$products/libPiHeader.dylib" "$products/PiPins.framework/PiPins"
    for product in "$products/vcgencmd" "$products/raspi-config-helper" "$products/pinctrl" "$products/i2cdetect" "$products/pigpiod" "$products/pitayaOS Settings.app" "$widgets" "$products/libPiHeader.dylib" "$products/PiPins.framework" \
            "$inside/libPiHeader.dylib" "$inside/PiPins.framework"; do
        codesign --verify --strict --deep "$product"
        # Only the widgets need an entitlement, the sandbox. One that is not allowed keeps a program from starting.
        entitlements="$(codesign -d --entitlements - "$product" 2>/dev/null | sed -n 's/.*\[Key\] //p')"
        expected=""; [ "$product" != "$widgets" ] || expected=com.apple.security.app-sandbox
        [ "$entitlements" = "$expected" ] || { echo "error: entitlements in $product: ${entitlements:-none}"; exit 1; }
        signature="$(codesign -dv "$product" 2>&1)"
        # Signed "ad hoc", pitayaOS Settings goes without it: see below.
        [ "$product" = "$products/pitayaOS Settings.app" ] && [[ "$signature" = *Signature=adhoc* ]] && continue
        [[ "$signature" =~ flags=[^\ ]*runtime ]] || { echo "error: no hardened runtime in $product"; exit 1; }
    done
    can_load_its_libraries "$products/pitayaOS Settings.app" || { echo "error: pitayaOS Settings would not start: macOS doesn't let it load its own libraries"; exit 1; }
    # A picture that is missing in the app would be an empty place in the menu bar, and no error.
    pictures="$(xcrun assetutil --info "$products/pitayaOS Settings.app/Contents/Resources/Assets.car")"
    for name in AppIcon MenuBarLogo; do grep -q "\"Name\" : \"$name\"" <<< "$pictures" || { echo "error: no picture $name in pitayaOS Settings"; exit 1; }; done
    # The simulated header is for debug builds only.
    if nm -gU "$products/libPiHeader.dylib" | grep -v ' _ph_'; then echo "error: libPiHeader exports more than its interface"; exit 1; fi
    for binary in "$products/pinctrl" "$products/i2cdetect" "$products/pigpiod" "$products/pitayaOS Settings.app/Contents/MacOS/pitayaOS Settings" "$inside/libPiHeader.dylib" "$inside/PiPins.framework/PiPins"; do
        if nm "$binary" | grep ' _sim_'; then echo "error: the simulated header is in $binary"; exit 1; fi
    done
    # No program may read the board's serial number or hardware ID.
    for binary in "$products/pitayaOS Settings.app/Contents/MacOS/pitayaOS Settings" "$widgets/Contents/MacOS/PiSettingsWidgets" "$inside/PiPins.framework/PiPins" "$products/libPiHeader.dylib" \
        "$products"/{vcgencmd,raspi-config-helper,pinctrl,i2cdetect,pigpiod}; do
        [ -s "$binary" ] || { echo "error: nothing to look at: $binary"; exit 1; }
        if LC_ALL=C grep -aqE 'IOPlatformSerialNumber|IOPlatformUUID|serial-number|gethostuuid|system_profiler' "$binary"; then echo "error: $binary asks for the board's serial number or hardware ID"; exit 1; fi
        # The linker notes where each source file was, and whoever passes the program on would pass on their user name with it.
        if LC_ALL=C grep -aqF -e "$HOME/" -e "$PWD/" "$binary"; then echo "error: $binary has the path of this folder in it"; exit 1; fi
    done
    # Without the declaration or its picture macOS shows an unknown Mac, and nobody would hear of it.
    contents="$products/pitayaOS Settings.app/Contents"; declared=UTExportedTypeDeclarations:0
    [ "$(/usr/libexec/PlistBuddy -c "Print :$declared:UTTypeTagSpecification:com.apple.device-model-code:0" "$contents/Info.plist")" = "RaspberryPi5,1" ] \
        && [ "$(/usr/libexec/PlistBuddy -c "Print :$declared:UTTypeConformsTo:0" "$contents/Info.plist")" = com.apple.mac ] \
        && [ -s "$contents/Resources/$(/usr/libexec/PlistBuddy -c "Print :$declared:UTTypeIcons:UTTypeIconFile" "$contents/Info.plist")" ] \
        && [ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$contents/Info.plist")" = io.xcr.PiSettings ] || { echo "error: pitayaOS Settings doesn't declare this computer's picture"; exit 1; }
    # With it macOS doesn't make the app active when somebody opens it, and the window comes up behind the others.
    if /usr/libexec/PlistBuddy -c "Print :LSUIElement" "$contents/Info.plist" > /dev/null 2>&1; then echo "error: pitayaOS Settings is declared as an app without a place in the Dock"; exit 1; fi
    Tools/make_wheels.py "$products/libPiHeader.dylib" build/wheels
    # Without pip, which wants its certificates even for files of this Mac, and doesn't find them on every Mac. A wheel is a ZIP file.
    for python in /usr/bin/python3 /opt/homebrew/bin/python3; do
        [ -x "$python" ] || continue
        trial="$(mktemp -d)"
        for wheel in build/wheels/*.whl; do "$python" -m zipfile -e "$wheel" "$trial"; done
        PYTHONPATH="$trial" "$python" -c 'import lgpio, smbus, spidev, gpiod.line, piheader.blinka, piheader.pulses'
        rm -r "$trial"
    done
    # What an installation puts on a Mac, as it lies there. /etc/paths has /usr/local/bin, so the Terminal finds the commands.
    install="build/install/usr/local"
    rm -rf build/install
    mkdir -p "$install/bin" "$install/libexec/PiUtilities" "$install/share/doc/raspi-config" "$install/share/doc/rpi-eeprom"
    cp "$products"/{vcgencmd,pinctrl,i2cdetect,pigpiod} raspi-config/raspi-config rpi-eeprom/rpi-eeprom-{config,update} "$install/bin"
    cp "$products/raspi-config-helper" rpi-eeprom/start-partition.sh boot-mode/boot-mode raspi-config/join-wifi.sh "$install/libexec/PiUtilities"
    cp raspi-config/{LICENSE,PORTING.md} "$install/share/doc/raspi-config"
    cp rpi-eeprom/{LICENSE,PORTING.md} "$install/share/doc/rpi-eeprom"
    chmod 755 "$install"/bin/* "$install"/libexec/PiUtilities/{raspi-config-helper,boot-mode,join-wifi.sh}
    # The version of all the commands together, and in the second line the number of what pitayaOS Settings may call: it grows only if something of that changes or goes.
    grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <(sed -n 1p raspi-config/VERSION) && grep -qE '^[1-9][0-9]*$' <(sed -n 2p raspi-config/VERSION) || { echo "error: raspi-config/VERSION has no version, or no number"; exit 1; }
    cp raspi-config/VERSION "$install/libexec/PiUtilities/version"
    chmod 644 "$install"/libexec/PiUtilities/{start-partition.sh,version}
    (cd build/install && find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 > ../install.sha256)
    # The script and its helper have to agree on the place.
    for command in raspi-config rpi-eeprom-config rpi-eeprom-update; do
        grep -q "/usr/local/libexec/PiUtilities/raspi-config-helper" "$install/bin/$command" || { echo "error: $command looks for its helper somewhere else"; exit 1; }
    done
    echo "in $products: pitayaOS Settings.app, vcgencmd, raspi-config-helper, pinctrl, i2cdetect, pigpiod, libPiHeader.dylib, PiPins.framework"
    exit
fi

quietly build-for-testing -configuration Debug build-for-testing
# The tests don't start the app.
can_load_its_libraries "build/DerivedData/Build/Products/Debug/pitayaOS Settings.app" || { echo "error: the debug build of pitayaOS Settings would not start: macOS doesn't let it load its own libraries"; exit 1; }
pythons=()
if [ -z "${2:-}" ] || [ "$2" = python ]; then
    # The oldest Python that the modules are for comes with Xcode, and Homebrew's is a new one. build/libraries has the libraries of others, if somebody has made it: see Python/tests/libraries.txt.
    for python in /usr/bin/python3 /opt/homebrew/bin/python3 build/libraries/bin/python; do [ ! -x "$python" ] || pythons+=("$python"); done
fi
if [ "${2:-}" = python ]; then bundles=(); elif [ -n "${2:-}" ]; then bundles=("$2Tests"); else bundles=(PiHeaderTests PiPinsTests pinctrlTests i2cdetectTests pigpiodTests PiKitTests vcgencmdTests raspi-config-helperTests PiSettingsTests); fi
products=build/DerivedData/Build/Products/Debug
jobs=()
# Bash 3.2, which macOS has, takes an empty list for an unset one.
for bundle in ${bundles[@]+"${bundles[@]}"}; do
    # The alarm lives on through exec: a test that hangs ends after two minutes, and its log says which one had begun.
    # Freed memory is overwritten, so that using it is noticed.
    MallocScribble=1 perl -e 'alarm 120; exec @ARGV or die' xcrun xctest "$products/$bundle.xctest" > "build/logs/$bundle.log" 2>&1 &
    jobs+=($!)
done
# Each pip has its own opinion on what a package may say. The folder is there after a build.
if [ -d build/wheels ]; then
    for python in ${pythons[@]+"${pythons[@]}"}; do
        "$python" -m pip --version > /dev/null 2>&1 || continue
        "$python" -m pip install --quiet --disable-pip-version-check --no-index --find-links build/wheels --target "$(mktemp -d)" lgpio smbus smbus2 spidev gpiod \
            || { echo "error: pip of $python doesn't take the packages"; exit 1; }
    done
fi
python_jobs=()
for index in "${!pythons[@]}"; do
    PIHEADER_LIBRARY="$PWD/$products/libPiHeader.dylib" PYTHONDONTWRITEBYTECODE=1 perl -e 'alarm 120; exec @ARGV or die' \
        "${pythons[$index]}" -m unittest discover -s Python/tests > "build/logs/python-$index.log" 2>&1 &
    python_jobs+=($!)
done
# The commands of Raspberry Pi's, each run a shell with many stand-ins: slow, so one Python is enough, in parts by the alphabet.
parts=(); part_jobs=()
for python in /opt/homebrew/bin/python3 build/libraries/bin/python; do
    if [ "${#pythons[@]}" -eq 0 ] || [ "${#parts[@]}" -gt 0 ] || ! "$python" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2> /dev/null; then continue; fi
    parts=("raspi_config a-z" "rpi_eeprom a-n" "rpi_eeprom o-p" "rpi_eeprom q-t" "rpi_eeprom u-z")
    for part in "${parts[@]}"; do
        COMMANDS=1 PIHEADER_LIBRARY="$PWD/$products/libPiHeader.dylib" PYTHONDONTWRITEBYTECODE=1 perl -e 'alarm 120; exec @ARGV or die' \
            "$python" -m unittest discover -s Python/tests -p "test_${part% *}.py" -k "*.test_[${part#* }]*" > "build/logs/${part/ /-}.log" 2>&1 &
        part_jobs+=($!)
    done
done
# With a launchctl and an nvram of its own, so nothing of this Mac is changed.
mode_job=""
if [ "${#pythons[@]}" -gt 0 ]; then perl -e 'alarm 120; exec @ARGV or die' bash boot-mode/test.sh > build/logs/boot-mode.log 2>&1 & mode_job=$!; fi
failed=0
if [ -n "$mode_job" ]; then
    if wait "$mode_job" && [ "$(tail -1 build/logs/boot-mode.log)" = "ALL OK" ]; then echo "boot-mode: $(grep -c '^ok ' build/logs/boot-mode.log) checks, OK"; else echo "boot-mode: FAILED, see build/logs/boot-mode.log"; grep '^BAD' build/logs/boot-mode.log | head -20 || true; failed=1; fi
fi
for index in "${!part_jobs[@]}"; do
    log="build/logs/${parts[$index]/ /-}.log"
    if wait "${part_jobs[$index]}" && grep -qE '^Ran [1-9][0-9]* tests?' "$log" && [[ "$(tail -1 "$log")" = OK* ]]; then
        echo "${parts[$index]}: $(grep -E '^Ran ' "$log"), $(tail -1 "$log")"
    else
        echo "${parts[$index]}: FAILED, see $log"; grep -E '^(FAIL|ERROR):' "$log" | head -20 || true; failed=1
    fi
done
for index in "${!python_jobs[@]}"; do
    log="build/logs/python-$index.log"
    if wait "${python_jobs[$index]}" && grep -qE '^Ran [1-9][0-9]* tests' "$log"; then
        echo "${pythons[$index]}: $(grep -E '^Ran ' "$log"), $(tail -1 "$log")"
    else
        echo "${pythons[$index]}: FAILED, see $log"; grep -E '^(FAIL|ERROR):' "$log" | head -20 || true; failed=1
    fi
done
for index in "${!jobs[@]}"; do
    log="build/logs/${bundles[$index]}.log"
    # No tests at all is a failure too.
    if wait "${jobs[$index]}" && grep -qE 'Test run with [1-9][0-9]* tests? .*passed' "$log"; then
        echo "${bundles[$index]}: $(grep -oE 'Test run with .*' "$log" | tail -1)"
    else
        echo "${bundles[$index]}: FAILED, see $log"; grep -E '✘' "$log" | head -20 || true; failed=1
    fi
done
exit "$failed"
