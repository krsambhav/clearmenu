# ClearMenu interface

ClearMenu is a desktop utility for checking and changing menu bar visibility. The main window puts layouts in a sidebar and keeps the active layout, search, visibility filters, and per-app switches together. Preferences follow the app list. At narrow window widths, layouts move to a horizontal strip.

The main window uses shadcn components backed by Radix interaction primitives. Plus Jakarta Sans is bundled for offline use. A restrained green accent marks selection and active controls, and dark mode follows macOS. Visibility is communicated through labels and switch position. Focus remains visible, and transitions respect Reduce Motion.

AppKit supplies the status bar item, popover, and app icons. The popover shows the active layout with quick actions to open the main window, reveal apps temporarily, or quit. The popover uses the system animation and native dismissal behavior.

Temporary reveal adds a countdown and a way to restore the layout. Permission and error messages appear beside the controls they affect. Layout creation and deletion confirmation stay inline.
