import AppKit
for s in NSScreen.screens { print(s.localizedName, "points:", s.frame.size, "scale:", s.backingScaleFactor, "main:", s == NSScreen.main) }
