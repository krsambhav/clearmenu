# ClearMenu interface

The main window has one menu bar list. The header shows the allowed and hidden counts, refresh, and temporary reveal. Search and visibility filters sit above the app switches. Preferences follow the list. Counts and switches describe ClearMenu’s rules. An allowed icon can still be unavailable in macOS or in the app itself.

The main window uses shadcn components backed by Radix interaction primitives. Plus Jakarta Sans is bundled for offline use. A restrained green accent marks selection and active controls, and dark mode follows macOS. Visibility is communicated through labels and switch position. Focus remains visible, and transitions respect Reduce Motion.

AppKit supplies the status bar item, popover, and app icons. The popover shows the version and build, with quick actions to open the main window, check for updates, reveal items temporarily, or quit. The popover uses the system animation and native dismissal behavior.

Temporary reveal adds a countdown and a way to hide items again. Permission and error messages appear beside the controls they affect.
