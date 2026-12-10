-- Presses one process's menu-bar icon through System Events.
-- Usage: osascript scripts/menubar-click.applescript <pid>
on run argv
	set thePid to (item 1 of argv) as integer
	tell application "System Events"
		tell (first process whose unix id is thePid)
			-- The app's own menus come first; its menu-bar icons are the last bar.
			set bars to count of menu bars
			click menu bar item 1 of menu bar bars
			return "MENUBAR-CLICK bar " & bars
		end tell
	end tell
end run
