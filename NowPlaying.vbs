' NowPlaying.vbs - launches the overlay with no console window.
'
' Running NowPlaying.ps1 from a shortcut flashes a PowerShell window at login;
' WScript.Shell.Run with intWindowStyle 0 starts it fully hidden instead.

Option Explicit

Dim fso, shell, scriptDir, command

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)

command = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File """ & _
          scriptDir & "\NowPlaying.ps1"""

' 0 = hidden window, False = don't wait for it to exit
shell.Run command, 0, False
