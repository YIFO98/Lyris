-- Reads every window of one process through System Events, the way an
-- assistive client does, and reports how many elements each one has.
-- Each direct child of a window is logged as it is read (role:count), so
-- a run that stops answering shows where it stopped.
-- Usage: osascript scripts/ax-walk.applescript <pid>
on run argv
	set thePid to (item 1 of argv) as integer
	tell application "System Events"
		tell (first process whose unix id is thePid)
			set report to ""
			set total to 0
			repeat with i from 1 to (count of windows)
				set direct to count of UI elements of window i
				repeat with j from 1 to direct
					set theRole to "?"
					set inside to -1
					try
						set theRole to role of UI element j of window i
					end try
					try
						set inside to count of (entire contents of UI element j of window i)
					end try
					log "AX-PART window " & i & " child " & j & " " & theRole & ":" & inside
				end repeat
				set everything to entire contents of window i
				set total to total + (count of everything)
				set report to report & "window " & i & " direct " & direct & " all " & (count of everything) & "; "
			end repeat
			return "AX-WALK " & report & "total " & total
		end tell
	end tell
end run
