' NowPlaying.vbs - launches the overlay with no console window.
'
' Running NowPlaying.ps1 from a shortcut flashes a PowerShell window at login;
' WScript.Shell.Run with intWindowStyle 0 starts it fully hidden instead. It also
' carries -ExecutionPolicy Bypass, so the script runs on a machine whose policy is
' the default Restricted without changing that policy.
'
' Any running instance is stopped first, so this doubles as the restart path:
' double-click it after editing the config and you get the new settings. Without
' that, a second launch would just exit on the single-instance mutex and look
' like nothing happened.
'
' The running instance is identified by the PID it writes to nowplaying.pid, NOT
' by scanning command lines for the script name - that matches any process merely
' holding the name as an argument, which means editors, shells and tooling get
' terminated as collateral.

Option Explicit

Dim fso, shell, wmi, procs, proc, scriptDir, command, pidFile, oldPid, stream, killed

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
pidFile = scriptDir & "\nowplaying.pid"

' --- stop any instance that's already running -------------------------------
killed = False

If fso.FileExists(pidFile) Then
    On Error Resume Next

    Set stream = fso.OpenTextFile(pidFile, 1)
    If Err.Number = 0 Then
        If Not stream.AtEndOfStream Then oldPid = Trim(stream.ReadLine())
        stream.Close()
    End If
    Err.Clear

    If IsNumeric(oldPid) Then
        Set wmi = GetObject("winmgmts:\\.\root\cimv2")
        If Err.Number = 0 Then
            ' Confirm the PID still belongs to a PowerShell process. PIDs get
            ' recycled, and a stale file must not terminate an unrelated program.
            Set procs = wmi.ExecQuery( _
                "SELECT ProcessId, Name FROM Win32_Process WHERE ProcessId = " & oldPid)
            For Each proc In procs
                If LCase(proc.Name) = "powershell.exe" Then
                    proc.Terminate()
                    killed = True
                End If
            Next
        End If
    End If

    fso.DeleteFile pidFile, True
    On Error Goto 0
End If

' Give the old process a moment to release the single-instance mutex; without
' this the new one can start first, lose the race, and exit immediately.
If killed Then WScript.Sleep 800

' --- start it ---------------------------------------------------------------
command = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File """ & _
          scriptDir & "\NowPlaying.ps1"""

' 0 = hidden window, False = don't wait for it to exit
shell.Run command, 0, False
