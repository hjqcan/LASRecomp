// macOS: the app's name before the rename (old_app.h). A "LAS Recomp.app" left in Applications: the start screen
// offers to move it to the Trash, once (settings.old_app_asked). This app itself still named "LAS Recomp.app" (a
// nightly Sparkle updated in place: Sparkle keeps the file name): old_app_rename_self renames it at launch.
#include "old_app.h"

#if defined(__APPLE__) && !PLAT_IOS
#import <AppKit/AppKit.h>
#include <crt_externs.h>

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "../paths.h"

static NSString *resolved(NSURL *u) { return u.URLByResolvingSymlinksInPath.URLByStandardizingPath.path; }

// Running as ".../LAS Recomp.app" with no ReAwakening.app beside it: renames the bundle to ReAwakening.app and
// starts it again from there (same arguments and environment), before the log or a window. Not from a read-only
// place (a DMG) or macOS's translocated copy of an app that wasn't moved yet. Fails quietly: the app starts as it is.
// The Dock keeps a pinned app across a rename. LARECOMP_RENAMED: set for the new process (main logs it).
extern "C" void old_app_rename_self(void) {
    @autoreleasepool {
        if (getenv("LARECOMP_RENAMED")) return;
        NSURL *me = NSBundle.mainBundle.bundleURL;
        if (![me.lastPathComponent isEqualToString:@"LAS Recomp.app"]) return;
        if ([me.path containsString:@"/AppTranslocation/"]) return;
        NSNumber *ro = nil;
        if ([me getResourceValue:&ro forKey:NSURLVolumeIsReadOnlyKey error:nil] && ro.boolValue) return;
        NSURL *to = [me.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"ReAwakening.app" isDirectory:YES];
        if ([NSFileManager.defaultManager fileExistsAtPath:to.path]) return;
        NSError *err = nil;
        if (![NSFileManager.defaultManager moveItemAtURL:me toURL:to error:&err]) {
            fprintf(stderr, "[boot] couldn't rename LAS Recomp.app to ReAwakening.app: %s\n", err.localizedDescription.UTF8String);
            return;
        }
        NSString *exe = [to.path stringByAppendingPathComponent:@"Contents/MacOS/lasrecomp"];
        setenv("LARECOMP_RENAMED", "1", 1);
        char **argv = *_NSGetArgv();
        argv[0] = (char *)exe.fileSystemRepresentation;
        execv(argv[0], argv);
        // (the restart failed: put the name back, so this process's own files are where it expects them)
        perror("[boot] restart as ReAwakening.app");
        unsetenv("LARECOMP_RENAMED");
        [NSFileManager.defaultManager moveItemAtURL:to toURL:me error:nil];
    }
}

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
extern "C" void old_app_rename_self(void) {}
std::string old_app_find(void) { return ""; }
bool old_app_trash(const std::string &path) { (void)path; return false; }
#endif
