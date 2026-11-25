// macOS: a "LAS Recomp.app" left in Applications from before the rename (old_app.h). The start screen offers to move
// it to the Trash, once (settings.old_app_asked).
#include "old_app.h"

#if defined(__APPLE__) && !PLAT_IOS
#import <AppKit/AppKit.h>

#include <stdio.h>
#include <stdlib.h>

#include "../paths.h"

static NSString *resolved(NSURL *u) { return u.URLByResolvingSymlinksInPath.URLByStandardizingPath.path; }

std::string old_app_find(void) {
    @autoreleasepool {
        NSString *self_path = resolved(NSBundle.mainBundle.bundleURL);
        NSMutableArray<NSString *> *dirs = [NSMutableArray array];
        if (const char *t = getenv("LARECOMP_OLD_APP_DIR")) [dirs addObject:[NSString stringWithUTF8String:t]];
        else {
            [dirs addObject:@"/Applications"];
            [dirs addObject:[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]];
            bool installed = false;  // (this app in one of them: a copy run from the DMG or a build folder doesn't ask)
            for (NSString *d in dirs)
                if ([self_path.stringByDeletingLastPathComponent isEqualToString:resolved([NSURL fileURLWithPath:d])])
                    installed = true;
            if (!installed) return "";
        }
        for (NSString *d in dirs) {
            NSURL *u = [NSURL fileURLWithPath:[d stringByAppendingPathComponent:@"LAS Recomp.app"] isDirectory:YES];
            if (![NSFileManager.defaultManager fileExistsAtPath:u.path]) continue;
            if ([resolved(u) isEqualToString:self_path]) continue;
            NSBundle *b = [NSBundle bundleWithURL:u];
            if (![b.bundleIdentifier isEqualToString:@RT_BUNDLE_ID]) continue;
            if (![[b objectForInfoDictionaryKey:@"CFBundleName"] isEqual:@"LAS Recomp"]) continue;
            bool running = false;
            for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:@RT_BUNDLE_ID])
                if (a.bundleURL && [resolved(a.bundleURL) isEqualToString:resolved(u)]) running = true;
            if (running) continue;
            return u.path.UTF8String;
        }
        return "";
    }
}

bool old_app_trash(const std::string &path) {
    @autoreleasepool {
        NSError *err = nil;
        NSURL *u = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()] isDirectory:YES];
        BOOL ok = [NSFileManager.defaultManager trashItemAtURL:u resultingItemURL:nil error:&err];
        fprintf(stderr, "[launcher] old app %s: %s%s\n", path.c_str(), ok ? "moved to the Trash" : "not moved: ",
                ok ? "" : err.localizedDescription.UTF8String);
        return ok;
    }
}

#else
std::string old_app_find(void) { return ""; }
bool old_app_trash(const std::string &path) { (void)path; return false; }
#endif
