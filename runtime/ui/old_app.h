// macOS: the app before the rename, a "LAS Recomp.app" still in Applications next to ReAwakening.app (a new DMG
// doesn't replace it: other name). runtime/ui/old_app.mm. Elsewhere these do nothing.
#pragma once
#include "../platform.h"

#include <string>

// The old copy to offer for the Trash, or "": one in /Applications or ~/Applications with our bundle ID and the old
// name inside too (a nightly Sparkle updated in place keeps the file name but says ReAwakening: not offered), not
// this app, not running. Only asked when this app runs from an Applications folder (not a DMG, Downloads or build/).
// LARECOMP_OLD_APP_DIR=<folder> (test): look there only, from wherever this app runs.
std::string old_app_find(void);
// Moves it to the Trash (the player can put it back). false: it couldn't (owned by another user, say).
bool old_app_trash(const std::string &path);
// (old_app_rename_self, called from main before anything else: declared there, it's C)
