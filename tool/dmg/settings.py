"""What the disk image for macOS looks like, for dmgbuild. See build.sh."""

app = defines["app"]  # noqa: F821, dmgbuild sets it

files = [(app, "Punktir.app")]
symlinks = {"Applications": "/Applications"}
icon = f"{app}/Contents/Resources/AppIcon.icns"

# There is a background@2x.png beside it for Retina displays.
background = defines["background"]  # noqa: F821
window_rect = ((240, 180), (640, 430))
icon_locations = {"Punktir.app": (160, 184), "Applications": (460, 184)}
icon_size = 112
text_size = 13

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

# The smallest one, macOS 10.15 and later can open it.
format = "ULMO"
