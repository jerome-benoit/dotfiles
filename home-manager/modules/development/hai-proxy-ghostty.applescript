on run argv
    set operation to item 1 of argv
    set ownedName to item 2 of argv
    set fieldSeparator to ASCII character 9
    tell application "__GHOSTTY_APPLICATION__"
        if operation is "snapshot" then
            set resultText to ""
            set tabCount to 0
            set tabIdentity to ""
            set windowIDs to id of every window
            repeat with windowID in windowIDs
                set w to window id (windowID as text)
                set tabIDs to id of every tab of w
                repeat with tabID in tabIDs
                    set t to tab id (tabID as text) of w
                    set tabCount to tabCount + 1
                    set tabIdentity to tabIdentity & ":" & id of t
                    considering case
                        set isOwnedTab to name override of t is ownedName
                    end considering
                    if isOwnedTab then
                        set terminalIDs to id of every terminal of t
                        repeat with terminalID in terminalIDs
                            set terminalSurface to terminal id (terminalID as text) of t
                            set resultText to resultText & id of t & fieldSeparator & (pid of terminalSurface as text) & fieldSeparator & tty of terminalSurface & linefeed
                        end repeat
                    end if
                end repeat
            end repeat
            return (tabCount as text) & tabIdentity & linefeed & resultText
        end if
        -- Re-scan at creation time: restored tabs must never receive input.
        set windowIDs to id of every window
        repeat with windowID in windowIDs
            set w to window id (windowID as text)
            set tabIDs to id of every tab of w
            repeat with tabID in tabIDs
                set t to tab id (tabID as text) of w
                considering case
                    set isOwnedTab to name override of t is ownedName
                end considering
                if isOwnedTab then
                    select tab t
                    activate
                    return "existing"
                end if
            end repeat
        end repeat
        if operation is "focus" then error "The HAI Proxy tab disappeared; run the launcher again."
        if operation is not "create" then error "Unknown launcher operation."
        set surfaceConfig to new surface configuration
        set command of surfaceConfig to item 3 of argv
        set wait after command of surfaceConfig to true
        set environment variables of surfaceConfig to {"PATH=" & item 4 of argv}
        if (count of windows) is 0 then
            set targetWindow to new window with configuration surfaceConfig
            set targetTab to selected tab of targetWindow
        else
            set targetWindow to front window
            set targetTab to new tab in targetWindow with configuration surfaceConfig
        end if
        set name override of targetTab to ownedName
        select tab targetTab
        activate
        return "created"
    end tell
end run
