//
//  MailboxCalls.h
//  BroadcomBCM2712Mailbox
//
//  Copyright 2026 Alex Garcia
//  SPDX-License-Identifier: Apache-2.0
//
//  How apps ask the Raspberry Pi 5's firmware for the board's state. The whole contract: plain C, no kernel headers, to be copied into the
//  app's project together with its version.
//
//  IOServiceOpen(service of class kMailboxService, mach_task_self(), 0, &connection), then IOConnectCallMethod() with the selectors below. Any
//  user may, but not an app in the App Sandbox: macOS's profile for those lists what they may open. Nothing here changes anything on the board. No request
//  asks for a serial number. The bootloader's settings can hold one, and MAC and IP addresses: so of them, and of its version, the driver hands on only
//  what it knows to be harmless, and has "hidden" in place of the rest (below, "What is hidden"). All other answers are the firmware's own words.
//  Root alone gets those two as the firmware gives them, with kMailboxReadOpen. WHOEVER READS THEM THAT WAY MUST NOT PRINT THEM INTO A LOG, nor put them into a report, an error's
//  message or a file that others can read: there may be somebody's addresses and serial number in them. What is only to be looked at is read with kMailboxReadWhole.
//  The service is there if the firmware answers at boot, and stays. A call takes as long as the firmware: a moment as a rule,
//  a second if it does not answer, and about six at the longest, if it is slow and much is asked at once. So call it from a thread that may wait.
//  IOServiceClose() waits until the calls that run on its connection have ended, and calls that come after it on that connection wait, too: close from
//  a thread that may wait, or when no call is running. Several threads may use one connection side by side.
//
//  What a driver knows: it may know fewer requests than this file, so ask kMailboxInterface first. It has a request if its count is greater than the
//  request's number, and it has kMailboxReadWhole if its count is greater than kMailboxBootloaderConfig. One that does not have them gives
//  kIOReturnBadArgument for the request and kIOReturnUnsupported for the selector. The count is the surer sign: kIOReturnUnsupported has other reasons, too.
//  The count does not tell of kMailboxReadOpen. To find that out call it with the right counts and kMailboxTemperature, for which nothing is asked of the firmware: a driver that has it gives
//  kIOReturnNotPrivileged, or kIOReturnBadArgument to root; one that has not gives kIOReturnUnsupported. A driver without it has the plain word "hidden" for comments and for empty lines, too.
//

#ifndef MailboxCalls_h
#define MailboxCalls_h

#include <stdint.h>

#define kMailboxService "BroadcomBCM2712Mailbox"
#define kMailboxServiceBefore "BCM2712Mailbox"  // a driver with the same calls may have this name: look for it if the first is not there

enum { kMailboxVersion = 1 };               // of this contract. A number never gets another meaning; new ones come at the end

enum {
    // Out: 2 scalars, kMailboxVersion of the driver and how many requests it knows (their numbers are 0 to that, less 1)
    kMailboxInterface = 0,
    // In: 1 scalar, the request. Out: 2 scalars, the firmware's own result code as 32 bits with a sign (0: good; -1: its text says what is wrong, for
    // example 'error=1 error_msg="Command not registered"') and the answer's age in milliseconds; and as the structure the firmware's text as it
    // is, but without a zero and without newlines at the end. A buffer of kMailboxTextLimit bytes is always enough; one of more than 4096 is refused.
    // An answer that is perhaps cut gives kIOReturnUnsupported (a driver without kMailboxReadWhole may hand it on as if it were whole). Of the bootloader's
    // settings and version it gives the filtered text, but cannot say that something is hidden: use kMailboxReadWhole for them
    kMailboxRead = 1,
    // Out: 2 scalars, the board's revision code and what the supply can give in mA. 0: not known. The revision
    // may be known later: ask again after kMailboxSilentFor
    kMailboxBoard = 2,
    // In: 1 scalar, the request, any of them. Out: 3 scalars, the first two and the structure as with kMailboxRead, and the third the flags below. An answer that
    // is perhaps cut comes with its flag, and without its last line if that has no newline at its end. So the text may be empty, with the flag
    kMailboxReadWhole = 3,
    // For root alone. In: 1 scalar, kMailboxBootloaderConfig or kMailboxBootloaderVersion; any other request gives kIOReturnBadArgument. Out: the same 3 scalars and the structure as with
    // kMailboxReadWhole, but the text is the firmware's own: nothing in it is hidden, so kMailboxSomethingHidden is never set. kMailboxPerhapsCut is as there, and the last line is
    // missing then, too, if it has no newline at its end. First the result code: only with 0 is the text the settings or the version. With another it is the firmware's error, and the
    // flags are 0 all the same. With the code 0 and the flags 0 the text is all that the firmware gave, but for newlines at the end.
    // The effective user of the program that calls must be 0. The driver looks at that with every call, not when the connection is opened: a program that gives up its rights loses this call, too, also
    // on a connection that it has opened as root. Whoever is not root gets kIOReturnNotPrivileged, whatever the request, and the firmware is not asked.
    // This text is not kept: each call asks the firmware anew, and waits for its turn like any other. The age is that of this answer. Nothing of it can come out with another call
    kMailboxReadOpen = 4,
    kMailboxSelectors
};

// The flags of kMailboxReadWhole and kMailboxReadOpen. Others may come: whoever needs a whole and open text asks for 0, and not for these two to be missing.
// First the result code: only with 0 is the text what was asked for. With another it is the firmware's error, and the flags may be 0 all the same: they say nothing of that.
// For the bootloader's settings: with any flag the text is good to look at, but NEVER the base for a change. Settings are written as a whole, so what is cut or
// hidden would be lost. A setting that is not in a cut text is not known, rather than not set, and one that is there may be overruled in what is missing.
// With the code 0 and without a flag the text is all that the firmware gave, but for newlines at the end. It is what the bootloader had at the last start, and not
// what its chip has now
enum {
    // The firmware's answer has 227 characters, newlines at the end counted: all the room there is. Whether it had more to say cannot be told
    kMailboxPerhapsCut = 1 << 0,
    // At least one line is not as the firmware gave it: perhaps a setting, perhaps only a comment. Whoever writes the text back would lose either. Empty lines set no flag, as they are what they were.
    // Only with kMailboxReadWhole, for kMailboxBootloaderConfig and kMailboxBootloaderVersion
    kMailboxSomethingHidden = 1 << 1
};

enum { kMailboxTextLimit = 2048 };

// The requests: each stands for a text of the driver's (the power chip for one per channel). The firmware's words come back as they are, but for the two of the
// bootloader's, which are filtered
enum {
    kMailboxTemperature = 0,                // measure_temp
    kMailboxThrottled,                      // get_throttled
    kMailboxClockArm,                       // measure_clock arm, and so on
    kMailboxClockCore,
    kMailboxClockH264,
    kMailboxClockIsp,
    kMailboxClockV3d,
    kMailboxClockUart,
    kMailboxClockPwm,
    kMailboxClockEmmc,
    kMailboxClockPixel,
    kMailboxClockVec,
    kMailboxClockHdmi,
    kMailboxClockDpi,
    kMailboxVoltsCore,                      // measure_volts core, and so on
    kMailboxVoltsSdramC,
    kMailboxVoltsSdramI,
    kMailboxVoltsSdramP,
    kMailboxPowerChip,                      // pmic_read_adc: every channel, a line each. Asked channel by channel, so its lines differ in age; the
                                            // answer's age is that of the oldest. As a rule they are less than a second apart; with a
                                            // firmware so slow that one call has no time for all of them the next one goes on, and
                                            // they may be up to about 15 seconds apart: whoever multiplies two lines looks at the age. A channel that could not be read is missing;
                                            // if none could, the call gives kIOReturnUnsupported. Its flags are always 0
    kMailboxFirmwareVersion,                // version
    kMailboxUsbMaxCurrent,                  // get_config usb_max_current_enable
    kMailboxBootloaderConfig,               // bootloader_config: the settings that the bootloader had at the last start, filtered
    kMailboxBootloaderVersion,              // bootloader_version, filtered
    kMailboxConfigArmFreq,                  // get_config arm_freq, and so on: the settings of config.txt
    kMailboxConfigV3dFreq,
    kMailboxConfigOverVoltageDelta,
    kMailboxConfigTempLimit,
    kMailboxConfigForceTurbo,
    kMailboxRequests
};

// What is hidden, for everybody and with every call but root's kMailboxReadOpen. The driver filters before it keeps an answer, and never keeps the unfiltered text. Every line stays one line, in its place; one that does not
// have exactly one of the forms below is hidden. A space, a tab, a carriage return or a byte above 0x7e fits none of them, but for the spaces in the version.
//   kMailboxBootloaderConfig:
//     KEY=number     as it is, if the key is in the driver's list of harmless ones (BOOT_ORDER, POWER_OFF_ON_HALT and others, no addresses, names or places)
//                    and the number is of 32 bits at most: digits, ten at most, perhaps with a minus before them; or 0x and one to eight hexadecimal digits
//     KEY=hidden     any other key or value, if the key is of A to Z, 0 to 9 and _
//     [filter]       as it is: [all] [none] [tryboot] [config.txt], a model such as [pi5] or [cm5], and [gpioN=0] or [gpioN=1] with N of one or two digits
//     [hidden]       any other filter, above all one by serial number, and any other line whose first character after blanks is [, such as "[none] " or "[pi4] # note": it is
//                    perhaps a filter, so nobody knows whom the lines after it are for, up to the next [all]
//     (empty)        an empty line, as it is, and not a sign that anything is hidden
//     #hidden        a line whose first character is #: a comment. It hides no setting, but the flag is set, since the comment itself is not there
//     hidden         everything else, and so perhaps a setting: what has no =, a key with other characters, a # after blanks, a line of blanks
//     From [config.txt] to the end the lines are config.txt's: only their keys go out, as KEY=hidden, and these may have small letters; filters, comments and empty lines as above.
//     After a line that only begins like it, such as "[config.txt] ", values are hidden to the end, too
//   kMailboxBootloaderVersion: as they are, a date and time, "version" with a hexadecimal number and a word in brackets, "timestamp" and "update-time" with a number, and
//     "capabilities" with 0x and a hexadecimal number. Any other line gives the word hidden, an empty one, too
// With a result code other than 0 the text is filtered, too, and as a rule only "hidden": go by the code.

// Milliseconds. An answer is kept, but for that of kMailboxReadOpen: within this time everybody gets the same one, however many ask. After a question without an answer nothing is
// asked for kMailboxSilentFor, and every call that would have to ask gives kIOReturnTimeout at once, but in the last 150 ms, when it waits for the
// end. While the firmware is slow calls wait for each other, first come, first served; for whom it takes more than five seconds until its question
// can be put, the call gives kIOReturnTimeout. The power chip's table, with its many questions, is the first to which that happens
enum { kMailboxFreshFor = 500, kMailboxPowerChipFreshFor = 1000, kMailboxSilentFor = 5000 };

// Errors: kIOReturnBadArgument     no such request, or wrong counts and sizes
//         kIOReturnNoSpace         the buffer is too small; nothing is copied
//         kIOReturnUnsupported     no such selector, a driver that is just ending (at open), another type than 0 at open, a firmware that answers no texts, or with
//                                  kMailboxRead an answer that is perhaps cut
//         kIOReturnNotPrivileged   kMailboxReadOpen, and the caller is not root
//         kIOReturnTimeout         no answer, or none now: ask again later
//         kIOReturnNotReady, or an error of Mach's (MACH_SEND_INVALID_DEST)    the driver has ended: close, and open it anew if it comes back
// With an error there is no text, never an old or made-up one.

#endif /* MailboxCalls_h */
