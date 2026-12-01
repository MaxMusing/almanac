# dmgbuild settings for Almanac.dmg: the window Finder shows when the disk image opens.
# Scripts/release.sh runs it as
#
#   dmgbuild -s Scripts/dmg-settings.py -D app=<Almanac.app> -D background=<background.tiff> \
#            [-D icon=<AppIcon.icns>] [-D format=UDZO] Almanac dist/Almanac.dmg
#
# dmgbuild writes the window layout (.DS_Store) itself, without Finder or AppleScript, so it works
# the same on a Mac with nobody logged in (CI). The background art comes from
# Scripts/dmg-background.py; the window size and icon slots below must match that script.
#
# dmgbuild executes this file with `defines` (the -D values) in scope; every top-level name it
# knows (format, files, window_rect, …) is a setting.

import os.path

app = defines["app"]
app_name = os.path.basename(app.rstrip("/"))

# --- Contents ---------------------------------------------------------------------------------

format = defines.get("format", "UDZO")
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
if defines.get("icon"):
    icon = defines["icon"]  # volume icon: the app's AppIcon.icns

# --- Window -----------------------------------------------------------------------------------

# A multi-resolution TIFF (1x + 2x), copied into the image as the hidden .background.tiff.
background = defines["background"]

# 660 × 400 points, matching WINDOW in Scripts/dmg-background.py. Origin is where it opens.
window_rect = ((200, 140), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
include_list_view_settings = False

icon_size = 128
text_size = 13
label_pos = "bottom"
arrange_by = None
show_icon_preview = False
show_item_info = False

# Icon centres, matching APP_SLOT and APPLICATIONS_SLOT in Scripts/dmg-background.py.
icon_locations = {
    app_name: (165, 180),
    "Applications": (495, 180),
}
