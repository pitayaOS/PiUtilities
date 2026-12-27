//
//  StatusLightCalls.h
//  BroadcomBCM2712StatusLight
//
//  Copyright 2026 Alex Garcia
//  SPDX-License-Identifier: Apache-2.0
//
//  How an app lets the Raspberry Pi 5's green status light flash with the disks. The whole contract: plain C, no kernel headers, to be copied into the
//  app's project together with its version. The driver does not exist yet.
//
//  Reading: the service's property kStatusLightFollowsDisks, true or false, for everybody and without opening anything:
//      IORegistryEntryCreateCFProperty(service, CFSTR(kStatusLightFollowsDisks), ...)
//  It is there before the service can be found, and has its new value before the call that switches it returns with kIOReturnSuccess.
//  A change of it is told as kIOMessageServicePropertyChange to those who asked for the service's interest (kIOGeneralInterest).
//
//  Switching: IOServiceOpen(service of class kStatusLightService, mach_task_self(), 0, &connection), IOConnectCallScalarMethod() with kStatusLightFollowDisks,
//  IOServiceClose(). Anybody may open it. Switching is for root and for whoever is logged in at the screen. Not for an app in the App Sandbox: macOS's profile for
//  those lists what they may open.
//
//  The setting is the driver's, not the connection's: it stays when the app closes it or ends, until somebody switches it or macOS ends. It is not kept over a
//  restart: the driver begins with false, and an app that wants it on sets it at login. Off gives the light back as it was before the driver first
//  switched it. The driver only ever touches the green light, never the red one for the power.
//
//  All disks count that macOS sees as a driver's (IOBlockStorageDriver): the NVMe, the SD card, disks at USB; not disk images. The light is on while there is something to
//  do, and shows that a disk was busy within a moment, not each command.
//

#ifndef StatusLightCalls_h
#define StatusLightCalls_h

#define kStatusLightService "BroadcomBCM2712StatusLight"        // there only on a board whose light the driver knows: without it, the app shows no such switch
#define kStatusLightFollowsDisks "Follows Disks"        // the property, a boolean

enum { kStatusLightVersion = 1 };       // of this contract. A number never gets another meaning; new ones come at the end

enum {
    kStatusLightInterface = 0,          // Out: 1 scalar, kStatusLightVersion of the driver
    kStatusLightFollowDisks = 1,        // In: 1 scalar, 1 on or 0 off. What it is already changes nothing and is no error
    kStatusLightSelectors
};

// Errors: kIOReturnNotPrivileged   switching by somebody who is neither root nor logged in at the screen
//         kIOReturnBadArgument     another number than 0 or 1, or wrong counts
//         kIOReturnUnsupported     no such selector, or another type than 0 at open
//         kIOReturnNotReady, or an error of Mach's (MACH_SEND_INVALID_DEST)    the driver has ended: close, and open it anew if it comes back

#endif /* StatusLightCalls_h */
