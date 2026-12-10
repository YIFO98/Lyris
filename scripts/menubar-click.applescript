-- Presses one process's menu-bar icon through System Events.
-- Usage: osascript scripts/menubar-click.applescript <pid>
on run argv
	set thePid to (item 1 of argv) as integer
	tell application "System Events"
		tell (first process whose unix id is thePid)
			-- The app's own menus come first; its menu-bar icons are the last bar.
			set bars to count of menu bars
			set theItem to menu bar item 1 of menu bar bars
			set about to ""
			try
				set about to (description of theItem) & " at " & (item 1 of (position of theItem as list)) & "," & (item 2 of (position of theItem as list))
			end try
			click theItem
			delay 1
			return "MENUBAR-CLICK bar " & bars & " items " & (count of menu bar items of menu bar bars) & " (" & about & ") windows after " & (count of windows)
		end tell
	end tell
end run
