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
//  user may, but not an app in the App Sandbox: macOS's profile for those lists what they may open. Nothing here changes anything on the board, and
//  nothing identifies it. The service is there if the firmware answers at boot, and stays. A call takes as long as the firmware: a moment as a rule,
//  a second if it does not answer, and about six at the longest, if it is slow and much is asked at once. So call it from a thread that may wait.
//  IOServiceClose() waits until the calls that run on its connection have ended, and calls that come after it on that connection wait, too: close from
//  a thread that may wait, or when no call is running. Several threads may use one connection side by side.
//

#ifndef MailboxCalls_h
#define MailboxCalls_h

#include <stdint.h>

#define kMailboxService "BroadcomBCM2712Mailbox"
#define kMailboxServiceBefore "BCM2712Mailbox"  // its name up to 1.0.0d2. If the first is not there, look for this one

enum { kMailboxVersion = 1 };               // of this contract. A number never gets another meaning; new ones come at the end

enum {
    // Out: 2 scalars, kMailboxVersion of the driver and how many requests it knows (their numbers are 0 to that, less 1)
    kMailboxInterface = 0,
    // In: 1 scalar, the request. Out: 2 scalars, the firmware's own result code as 32 bits with a sign (0: good; -1: its text says what is wrong, for
    // example 'error=1 error_msg="Command not registered"') and the answer's age in milliseconds; and as the structure the firmware's text as it
    // is, but without a zero and without a newline at the end. A buffer of kMailboxTextLimit bytes is always enough; one of more than 4096 is refused
    kMailboxRead = 1,
    // Out: 2 scalars, the board's revision code and what the supply can give in mA. 0: not known. The revision
    // may be known later: ask again after kMailboxSilentFor
    kMailboxBoard = 2,
    kMailboxSelectors
};

enum { kMailboxTextLimit = 2048 };

// The requests: each stands for a text of the driver's (the power chip for one per channel), and the firmware's words come back as they are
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
                                            // if none could, the call gives kIOReturnUnsupported
    kMailboxFirmwareVersion,                // version
    kMailboxUsbMaxCurrent,                  // get_config usb_max_current_enable
    kMailboxRequests
};

// Milliseconds. An answer is kept: within this time everybody gets the same one, however many ask. After a question without an answer nothing is
// asked for kMailboxSilentFor, and every call that would have to ask gives kIOReturnTimeout at once, but in the last 150 ms, when it waits for the
// end. While the firmware is slow calls wait for each other, first come, first served; for whom it takes more than five seconds until its question
// can be put, the call gives kIOReturnTimeout. The power chip's table, with its many questions, is the first to which that happens
enum { kMailboxFreshFor = 500, kMailboxPowerChipFreshFor = 1000, kMailboxSilentFor = 5000 };

// Errors: kIOReturnBadArgument     no such request, or wrong counts and sizes
//         kIOReturnNoSpace         the buffer is too small; nothing is copied
//         kIOReturnUnsupported     no such selector, a driver that is just ending (at open), another type than 0 at open, or a firmware that answers no texts, or not whole
//         kIOReturnTimeout         no answer, or none now: ask again later
//         kIOReturnNotReady, or an error of Mach's (MACH_SEND_INVALID_DEST)    the driver has ended: close, and open it anew if it comes back
// With an error there is no text, never an old or made-up one.

#endif /* MailboxCalls_h */
