// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include "HeaderPort.h"
#include "HeaderCalls.h"

static kern_return_t find(const char *service, const char *name, io_service_t *found) {
    CFMutableDictionaryRef matching = IOServiceMatching(service);
    if (!matching) return kIOReturnNoMemory;
    if (name) {
        CFStringRef text = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
        const void *key = CFSTR(kHeaderNameProperty), *value = text;
        CFDictionaryRef properties = text ? CFDictionaryCreate(NULL, &key, &value, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) : NULL;
        if (properties) CFDictionarySetValue(matching, CFSTR(kIOPropertyMatchKey), properties);
        if (text) CFRelease(text);
        if (!properties) { CFRelease(matching); return kIOReturnNoMemory; }
        CFRelease(properties);
    }
    *found = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    return *found ? kIOReturnSuccess : kIOReturnNotFound;
}

static kern_return_t driver_open(const char *service, const char *name, io_connect_t *connection) {
    io_service_t found;
    kern_return_t result = find(service, name, &found);
    if (result != kIOReturnSuccess) return result;
    result = IOServiceOpen(found, mach_task_self(), 0, connection);
    IOObjectRelease(found);
    return result;
}

static bool driver_exists(const char *service, const char *name) {
    io_service_t found;
    if (find(service, name, &found) != kIOReturnSuccess) return false;
    IOObjectRelease(found);
    return true;
}

static void driver_close(io_connect_t connection) {
    IOServiceClose(connection);
}

const HeaderPort driver_port = { driver_open, driver_exists, driver_close, IOConnectCallMethod };
