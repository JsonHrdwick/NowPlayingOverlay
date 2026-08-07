# NowPlaying.ps1
#
# Now-playing surfaces for Windows 11, replacing the top-left media OSD that
# Windows 10 drew and Windows 11 removed.
#
# Reads Windows' System Media Transport Controls (SMTC) - the same source the old
# OSD used - so it works with any media app that publishes there, not just Spotify,
# and is independent of the app's version or any client-side mods.
#
# Two surfaces, one poll loop:
#   * Overlay    - top-left card. Shows on media keys and playback changes.
#   * Tray popup - compact card beside the notification area. Shows on track change.
#
# Requires NowPlayingReader.dll - run build.ps1 once to produce it.

# Defaults live here; NowPlaying.config.psd1 overrides them; anything passed
# explicitly on the command line overrides both (handy for trying a value out
# without editing the file).
[CmdletBinding()]
param(
    [ValidateSet('Tray', 'Overlay', 'Both')]
    [string]$Mode = 'Tray',
    [int]$PollMs = 350,

    [ValidateSet('TopLeft', 'TopCenter', 'TopRight',
                 'BottomLeft', 'BottomCenter', 'BottomRight', 'Center')]
    [string]$OverlayAnchor = 'TopLeft',
    [int]$OverlayOffsetX   = 24,
    [int]$OverlayOffsetY   = 24,
    [double]$OverlayScale  = 1.5,
    [int]$OverlayHoldMs    = 3000,
    [bool]$ShowAlbum       = $false,

    [int]$TrayGap             = 8,
    [double]$TrayScale        = 1.0,
    [int]$TrayHoldMs          = 4000,
    [bool]$TrayAlwaysVisible  = $false,

    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'

# Single instance: a startup shortcut plus a manual launch shouldn't stack overlays.
# Created unowned, then acquired - the second instance fails the acquire and exits.
$mutex = New-Object System.Threading.Mutex($false, 'Local\NowPlayingOverlay')
if (-not $mutex.WaitOne(0)) { return }

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
# WinForms supplies NotifyIcon; WPF has no tray-icon primitive of its own. Its
# message pump is driven by the WPF dispatcher, so the two coexist fine.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# $here is src/ - implementation, build output and runtime scratch all live here.
# $root is the folder above, holding only what a user touches: the launcher,
# their config, and the docs.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here

# The launcher stops the running instance by reading this file. Matching on the
# command line instead would be far too broad - it terminates any process that
# merely mentions the script name, including editors and shells that happen to
# have it in an argument.
$pidFile = Join-Path $here 'nowplaying.pid'
Set-Content -Path $pidFile -Value $PID -Encoding ASCII

# --- Configuration --------------------------------------------------------

function Write-Note {
    param([string]$Message)
    if ($env:NOWPLAYING_DEBUG) {
        "$(Get-Date -Format o)  $Message" | Add-Content (Join-Path $here 'nowplaying-error.log')
    }
}

# The config lives in the root beside the launcher, not down here in src/ - it's
# the one file a user is expected to edit.
if (-not $ConfigPath) { $ConfigPath = Join-Path $root 'NowPlaying.config.psd1' }

# The real config is gitignored so personal settings never surface as repository
# changes. Seed it from the template on first run, so a fresh clone is editable
# without anyone having to know to copy a file.
$configTemplate = Join-Path $here 'NowPlaying.config.example.psd1'
if (-not (Test-Path $ConfigPath) -and (Test-Path $configTemplate)) {
    try {
        Copy-Item $configTemplate $ConfigPath
        Write-Note "config: created $ConfigPath from the template"
    } catch {
        Write-Note "config: could not create $ConfigPath - using defaults. $($_.Exception.Message)"
    }
}

# Captured once: a value given on the command line must keep winning over the file
# across every later reload, so this can't be re-read from $PSBoundParameters after
# the parameters have been reassigned.
$script:CliOverrides = @($PSBoundParameters.Keys)
$script:KnownSettings = (Get-Command $PSCommandPath).Parameters.Keys

function Read-Config {
    if (-not (Test-Path $script:ConfigPath)) { return }
    try {
        # Import-PowerShellDataFile parses the file as data only - nothing in it
        # is executed, so a stray edit can't turn the config into a script.
        $config = Import-PowerShellDataFile -Path $script:ConfigPath

        foreach ($name in $config.Keys) {
            if ($name -notin $script:KnownSettings) {
                Write-Note "config: ignoring unknown setting '$name'"
                continue
            }
            if ($name -in $script:CliOverrides) { continue }
            Set-Variable -Name $name -Value $config[$name] -Scope Script
        }
    } catch {
        Write-Note "config: failed to read $script:ConfigPath - keeping current values. $($_.Exception.Message)"
    }

    # Set-Variable bypasses the [ValidateSet] attributes on the parameters, so the
    # enum-ish settings are re-checked here and fall back rather than failing at use time.
    $validAnchors = @('TopLeft', 'TopCenter', 'TopRight',
                      'BottomLeft', 'BottomCenter', 'BottomRight', 'Center')
    if ($script:OverlayAnchor -notin $validAnchors) {
        Write-Note "config: OverlayAnchor '$script:OverlayAnchor' is not valid - using TopLeft"
        $script:OverlayAnchor = 'TopLeft'
    }
    if ($script:Mode -notin @('Tray', 'Overlay', 'Both')) {
        Write-Note "config: Mode '$script:Mode' is not valid - using Tray"
        $script:Mode = 'Tray'
    }

    # Pinned: the tray card stays on screen permanently instead of fading. Meaningless
    # in Overlay mode, where the tray card is never used at all.
    $script:trayPinned = ($script:TrayAlwaysVisible -and $script:Mode -ne 'Overlay')
}

Read-Config

$readerDll = Join-Path $here 'NowPlayingReader.dll'
if (-not (Test-Path $readerDll)) {
    # Build on demand so a fresh clone runs straight from the launcher, with no
    # separate setup step and no reason for build.ps1 to sit in the root.
    $builder = Join-Path $here 'build.ps1'
    if (Test-Path $builder) {
        Write-Note 'reader: NowPlayingReader.dll missing - building it'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $builder 2>&1 | Out-Null
    }
}
if (-not (Test-Path $readerDll)) {
    throw "NowPlayingReader.dll is missing and could not be built. Run src\build.ps1 directly to see the error."
}
Add-Type -Path $readerDll

# GetAsyncKeyState lets us notice a media keypress even when it doesn't change
# anything observable - e.g. pressing Next twice quickly. The 0x0001 bit means
# "pressed since the last call", so polling it also clears it.
#
# FindWindow/GetWindowRect locate the notification area so the tray popup can be
# anchored to its actual left edge, which moves as tray icons come and go.
Add-Type -Namespace Native -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
[DllImport("user32.dll", SetLastError=true)] public static extern IntPtr FindWindow(string cls, string name);
[DllImport("user32.dll", SetLastError=true)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr child, string cls, string name);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll", SetLastError=true)] public static extern int GetWindowLong(IntPtr hwnd, int index);
[DllImport("user32.dll", SetLastError=true)] public static extern int SetWindowLong(IntPtr hwnd, int index, int newLong);
[DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT point);
public struct RECT { public int Left, Top, Right, Bottom; }
public struct POINT { public int X, Y; }
'@

# --- Windows --------------------------------------------------------------

$overlayXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize"
        SizeToContent="WidthAndHeight" Opacity="0" Visibility="Hidden"
        WindowStartupLocation="Manual" Focusable="False">
  <Border Background="#F01C1C1C" CornerRadius="9" Padding="9" BorderThickness="1" BorderBrush="#26FFFFFF">
    <Border.Effect>
      <DropShadowEffect BlurRadius="20" ShadowDepth="0" Opacity="0.55" Color="#000000"/>
    </Border.Effect>
    <StackPanel Orientation="Horizontal">
      <Border Width="64" Height="64" CornerRadius="6">
        <Border.Background>
          <ImageBrush x:Name="ArtBrush" Stretch="UniformToFill"/>
        </Border.Background>
      </Border>
      <StackPanel Margin="10,0,0,0" VerticalAlignment="Center" MaxWidth="300">
        <TextBlock x:Name="TrackTitle" Foreground="#FFFFFFFF" FontSize="15" FontWeight="SemiBold"
                   TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="TrackArtist" Foreground="#CCFFFFFF" FontSize="12.5" Margin="0,2,0,0"
                   TextTrimming="CharacterEllipsis"/>
        <!-- Overlay only. The tray card has no room for a third line. -->
        <TextBlock x:Name="TrackAlbum" Foreground="#99FFFFFF" FontSize="11.5" Margin="0,2,0,0"
                   TextTrimming="CharacterEllipsis" Visibility="Collapsed"/>
        <StackPanel Orientation="Horizontal" Margin="0,5,0,0">
          <!-- Vector glyph rather than an icon font: no dependency on Segoe MDL2
               being present, and it scales cleanly with the LayoutTransform. -->
          <Path x:Name="StatusIcon" Fill="#8AFFFFFF" Width="8" Height="9"
                Stretch="Uniform" VerticalAlignment="Center"/>
          <TextBlock x:Name="TrackStatus" Foreground="#8AFFFFFF" FontSize="11"
                     Margin="5,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
      </StackPanel>
    </StackPanel>
  </Border>
</Window>
'@

# Sized to sit inside a standard 48px taskbar rather than tower over it.
$trayXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize"
        SizeToContent="WidthAndHeight" Opacity="0"
        WindowStartupLocation="Manual" Focusable="False">
  <Border Background="#F01C1C1C" CornerRadius="7" Padding="6" BorderThickness="1" BorderBrush="#26FFFFFF">
    <Border.Effect>
      <DropShadowEffect BlurRadius="14" ShadowDepth="0" Opacity="0.5" Color="#000000"/>
    </Border.Effect>
    <StackPanel Orientation="Horizontal">
      <Border Width="32" Height="32" CornerRadius="4">
        <Border.Background>
          <ImageBrush x:Name="TrayArt" Stretch="UniformToFill"/>
        </Border.Background>
      </Border>
      <StackPanel Margin="8,0,2,0" VerticalAlignment="Center" MaxWidth="240">
        <TextBlock x:Name="TrayTitle" Foreground="#FFFFFFFF" FontSize="11.5" FontWeight="SemiBold"
                   TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="TrayArtist" Foreground="#B3FFFFFF" FontSize="10" Margin="0,1,0,0"
                   TextTrimming="CharacterEllipsis"/>
      </StackPanel>
      <!-- In Tray mode this card also reports play/pause, so it needs the glyph. -->
      <Path x:Name="TrayStatusIcon" Fill="#8AFFFFFF" Width="11" Height="12"
            Stretch="Uniform" VerticalAlignment="Center" Margin="16,0,10,0"/>
    </StackPanel>
  </Border>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$overlayXaml)))
$artBrush   = $window.FindName('ArtBrush')
$titleText  = $window.FindName('TrackTitle')
$artistText = $window.FindName('TrackArtist')
$albumText  = $window.FindName('TrackAlbum')
$statusText = $window.FindName('TrackStatus')
$statusIcon = $window.FindName('StatusIcon')

$trayWindow     = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$trayXaml)))
$trayArt        = $trayWindow.FindName('TrayArt')
$trayTitle      = $trayWindow.FindName('TrayTitle')
$trayArtist     = $trayWindow.FindName('TrayArtist')
$trayStatusIcon = $trayWindow.FindName('TrayStatusIcon')

# Transport glyphs, drawn in a 9x10 box and stretched to fit the Path.
$Glyphs = @{
    Playing = 'M 0,0 L 9,5 L 0,10 Z'                                     # triangle
    Paused  = 'M 0,0 L 3,0 L 3,10 L 0,10 Z M 6,0 L 9,0 L 9,10 L 6,10 Z'  # two bars
    Stopped = 'M 0,0 L 9,0 L 9,10 L 0,10 Z'                              # square
}

# Scale each card as one unit. LayoutTransform (rather than RenderTransform) so
# SizeToContent measures the scaled size and the window fits it exactly.
# Everything is vector or re-rendered text, so it stays sharp at any multiplier.
if ($OverlayScale -ne 1.0) {
    $window.Content.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($OverlayScale, $OverlayScale)
}
if ($TrayScale -ne 1.0) {
    $trayWindow.Content.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($TrayScale, $TrayScale)
}

# Shown immediately at zero opacity, off-screen. A window that has never been shown
# has no PresentationSource, and without one there's no device transform to convert
# the tray's physical pixels into WPF's DIPs.
$trayWindow.Left = -10000
$trayWindow.Top  = -10000
$trayWindow.Show()

# --- Positioning ----------------------------------------------------------

function Set-OverlayPosition {
    # Recomputed on every show rather than once at startup: the card is
    # SizeToContent, so its width changes with the track name, and any anchor
    # other than TopLeft depends on that width.
    $window.UpdateLayout()
    $area = [System.Windows.SystemParameters]::WorkArea
    $width  = $window.ActualWidth
    $height = $window.ActualHeight

    switch -Regex ($OverlayAnchor) {
        'Left$'  { $left = $area.Left  + $OverlayOffsetX; break }
        'Right$' { $left = $area.Right - $width - $OverlayOffsetX; break }
        default  { $left = $area.Left  + (($area.Width - $width) / 2) }   # *Center
    }
    switch -Regex ($OverlayAnchor) {
        '^Top'    { $top = $area.Top    + $OverlayOffsetY; break }
        '^Bottom' { $top = $area.Bottom - $height - $OverlayOffsetY; break }
        default   { $top = $area.Top    + (($area.Height - $height) / 2) }  # Center
    }

    $window.Left = $left
    $window.Top  = $top
}

function Get-TrayRect {
    $taskbar = [Native.Win]::FindWindow('Shell_TrayWnd', $null)
    if ($taskbar -eq [IntPtr]::Zero) { return $null }
    $notify = [Native.Win]::FindWindowEx($taskbar, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
    if ($notify -eq [IntPtr]::Zero) { return $null }
    $rect = New-Object Native.Win+RECT
    if (-not [Native.Win]::GetWindowRect($notify, [ref]$rect)) { return $null }
    return $rect
}

function Convert-ToDip {
    param($Window, [double]$X, [double]$Y)
    $source = [System.Windows.PresentationSource]::FromVisual($Window)
    if ($source -and $source.CompositionTarget) {
        return $source.CompositionTarget.TransformFromDevice.Transform(
            (New-Object System.Windows.Point($X, $Y)))
    }
    return (New-Object System.Windows.Point($X, $Y))
}

function Set-TrayPosition {
    $trayWindow.UpdateLayout()
    $rect = Get-TrayRect
    if ($rect) {
        $topLeft     = Convert-ToDip $trayWindow $rect.Left $rect.Top
        $bottomRight = Convert-ToDip $trayWindow $rect.Right $rect.Bottom
        $trayHeight  = $bottomRight.Y - $topLeft.Y
        # Right-aligned against the tray's left edge, centred on the taskbar strip.
        $trayWindow.Left = $topLeft.X - $trayWindow.ActualWidth - $TrayGap
        $trayWindow.Top  = $topLeft.Y + (($trayHeight - $trayWindow.ActualHeight) / 2)
    } else {
        # Taskbar hidden or auto-hiding: fall back to the work area's bottom-right.
        $area = [System.Windows.SystemParameters]::WorkArea
        $trayWindow.Left = $area.Right  - $trayWindow.ActualWidth  - 12
        $trayWindow.Top  = $area.Bottom - $trayWindow.ActualHeight - 12
    }
}

# --- Show / hide ----------------------------------------------------------

function New-Fade {
    param([double]$From, [double]$To, [int]$Ms)
    New-Object System.Windows.Media.Animation.DoubleAnimation(
        $From, $To, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($Ms)))
}

# Assigning $window.Topmost = $true when it is ALREADY $true is a no-op in WPF - the
# property doesn't change, so no SetWindowPos is issued and the window keeps whatever
# position it has within the topmost band. The taskbar is itself topmost, so anything
# that raises it (clicking it, re-pinning icons) leaves the tray popup stranded behind
# it, invisible. Re-asserting HWND_TOPMOST directly is what actually lifts it.
$HWND_TOPMOST   = [IntPtr](-1)
$SWP_NOSIZE     = 0x0001
$SWP_NOMOVE     = 0x0002
$SWP_NOACTIVATE = 0x0010

# The cards are hit-testable so they can respond to hover and click, which makes
# WS_EX_NOACTIVATE essential: without it, clicking one activates its window and
# pulls focus out of whatever you were typing in.
$GWL_EXSTYLE       = -20
$WS_EX_NOACTIVATE  = 0x08000000

function Set-AlwaysOnTop {
    param($Window)
    $handle = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
    if ($handle -ne [IntPtr]::Zero) {
        [void][Native.Win]::SetWindowPos($handle, $HWND_TOPMOST, 0, 0, 0, 0,
            ($SWP_NOSIZE -bor $SWP_NOMOVE -bor $SWP_NOACTIVATE))
        $style = [Native.Win]::GetWindowLong($handle, $GWL_EXSTYLE)
        if (($style -band $WS_EX_NOACTIVATE) -eq 0) {
            [void][Native.Win]::SetWindowLong($handle, $GWL_EXSTYLE, ($style -bor $WS_EX_NOACTIVATE))
        }
    }
}

# Hide timers are restarted on every show, so rapid changes keep the card up.
$hideTimer = New-Object System.Windows.Threading.DispatcherTimer
$hideTimer.Interval = [TimeSpan]::FromMilliseconds($OverlayHoldMs)

$trayHideTimer = New-Object System.Windows.Threading.DispatcherTimer
$trayHideTimer.Interval = [TimeSpan]::FromMilliseconds($TrayHoldMs)

function Hide-Overlay {
    $hideTimer.Stop()
    $fade = New-Fade $window.Opacity 0.0 260
    $fade.Add_Completed({ $window.Visibility = 'Hidden' })
    $window.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)
}

function Hide-TrayPopup {
    $trayHideTimer.Stop()
    $trayWindow.BeginAnimation([System.Windows.Window]::OpacityProperty, (New-Fade $trayWindow.Opacity 0.0 300))
}

$hideTimer.Add_Tick({ Hide-Overlay }) | Out-Null
$trayHideTimer.Add_Tick({ Hide-TrayPopup }) | Out-Null

function Show-Overlay {
    $window.Visibility = 'Visible'
    Set-OverlayPosition
    Set-AlwaysOnTop $window
    $window.BeginAnimation([System.Windows.Window]::OpacityProperty, (New-Fade $window.Opacity 1.0 140))
    $hideTimer.Stop()
    $hideTimer.Start()
}

function Show-TrayPopup {
    Set-TrayPosition
    Set-AlwaysOnTop $trayWindow
    $trayWindow.BeginAnimation([System.Windows.Window]::OpacityProperty, (New-Fade $trayWindow.Opacity 1.0 180))
    # When pinned there is no hide timer at all - the card simply stays up.
    if (-not $trayPinned) {
        $trayHideTimer.Stop()
        $trayHideTimer.Start()
    }
}

# --- Hover to keep, click to dismiss ---------------------------------------
# Hovering pauses the countdown so a card can be read at leisure; leaving starts
# it fresh rather than resuming, so the card doesn't vanish the instant the
# pointer moves off. Clicking retires it immediately.
#
# Hover is derived from the cursor position on each poll rather than from
# MouseEnter/MouseLeave. Those events are not dependable on these windows -
# topmost, non-activating and layered - and were observed firing MouseLeave
# roughly a second after entry with the cursor completely stationary, which
# restarted the countdown and defeated the whole feature.

$script:OverlayHovered = $false
$script:TrayHovered    = $false

function Test-CursorOver {
    param($Window)
    $handle = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
    if ($handle -eq [IntPtr]::Zero) { return $false }
    $rect = New-Object Native.Win+RECT
    if (-not [Native.Win]::GetWindowRect($handle, [ref]$rect)) { return $false }
    $point = New-Object Native.Win+POINT
    if (-not [Native.Win]::GetCursorPos([ref]$point)) { return $false }
    return ($point.X -ge $rect.Left -and $point.X -lt $rect.Right -and
            $point.Y -ge $rect.Top  -and $point.Y -lt $rect.Bottom)
}

$VK_LBUTTON = 0x01

function Update-HoverState {
    # Drained every tick, so a click somewhere else can't be mistaken for one on
    # the card the next time the cursor happens to be over it.
    $clicked = ([Native.Win]::GetAsyncKeyState($VK_LBUTTON) -band 0x0001) -ne 0

    if ($window.Visibility -eq 'Visible' -and $window.Opacity -gt 0) {
        $over = Test-CursorOver $window
        if ($over -and $clicked) {
            $script:OverlayHovered = $false
            Hide-Overlay
        } elseif ($over) {
            $hideTimer.Stop()
            $script:OverlayHovered = $true
        } elseif ($script:OverlayHovered) {
            $script:OverlayHovered = $false
            $hideTimer.Stop(); $hideTimer.Start()   # fresh countdown on leaving
        }
    } else {
        $script:OverlayHovered = $false
    }

    # A pinned tray card has no countdown, so neither hover nor click retires it.
    if (-not $script:trayPinned -and $trayWindow.Opacity -gt 0) {
        $over = Test-CursorOver $trayWindow
        if ($over -and $clicked) {
            $script:TrayHovered = $false
            Hide-TrayPopup
        } elseif ($over) {
            $trayHideTimer.Stop()
            $script:TrayHovered = $true
        } elseif ($script:TrayHovered) {
            $script:TrayHovered = $false
            $trayHideTimer.Stop(); $trayHideTimer.Start()
        }
    } else {
        $script:TrayHovered = $false
    }
}

function Limit-Text {
    param([string]$Text, [int]$Max)
    if (-not $Text) { return '' }
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max - 3) + '...'
}

function Convert-ToBitmap {
    param([byte[]]$Bytes)
    if (-not $Bytes -or $Bytes.Length -eq 0) { return $null }
    try {
        $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.StreamSource       = New-Object System.IO.MemoryStream (,$Bytes)
        $bitmap.CacheOption        = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        # Art sits in a 64pt box, so decode at 2x the on-screen size for sharpness.
        $bitmap.DecodePixelWidth   = [int](128 * $OverlayScale)
        $bitmap.EndInit()
        $bitmap.Freeze()
        return $bitmap
    } catch {
        return $null
    }
}

# --- Poll loop ------------------------------------------------------------

$script:LastKey      = $null   # title|artist|status, for change detection
$script:LastArtKey   = $null   # title|artist, identifies the track itself
$script:LoadedArtKey = $null   # which track's art is actually in the brushes
$script:Primed       = $false  # suppress popups for the first sample at launch

$MediaKeys = @(0xB3, 0xB0, 0xB1)   # play/pause, next, previous

$pollTimer = New-Object System.Windows.Threading.DispatcherTimer
$pollTimer.Interval = [TimeSpan]::FromMilliseconds($PollMs)
$pollTimer.Add_Tick({
    # Drain the media keys every tick so the "pressed since last call" bit stays fresh.
    $keyPressed = $false
    foreach ($vk in $MediaKeys) {
        if (([Native.Win]::GetAsyncKeyState($vk) -band 0x0001) -ne 0) { $keyPressed = $true }
    }

    # Must run every tick, before any early return - a card can be hovered long
    # after the metadata last changed.
    Update-HoverState

    try {
        $now = [NowPlaying]::Read()          # metadata only - no art on this path
        if (-not $now) {
            if ($env:NOWPLAYING_DEBUG) {
                "$(Get-Date -Format o)  Read() returned null (no session, or timed out)" |
                    Add-Content (Join-Path $here 'nowplaying-error.log')
            }
            return
        }

        # A pinned card is never re-shown, so it would otherwise drift out of place as
        # the notification area resizes, and would stay buried the first time anything
        # raises the taskbar. Re-anchor and re-assert on every tick instead.
        if ($trayPinned -and $script:Primed) {
            Set-TrayPosition
            Set-AlwaysOnTop $trayWindow
        }

        $key = '{0}|{1}|{2}' -f $now.Title, $now.Artist, $now.Status
        $changed = ($key -ne $script:LastKey)
        if (-not $changed -and -not $keyPressed) { return }
        $script:LastKey = $key

        # First sample just establishes state - don't flash anything on login.
        # A pinned card is the exception: it's meant to be up from the start, so it
        # falls through and renders the current track immediately.
        if (-not $script:Primed) {
            $script:Primed = $true
            $script:LastArtKey = '{0}|{1}' -f $now.Title, $now.Artist
            if (-not $trayPinned) { return }
        }

        $artKey = '{0}|{1}' -f $now.Title, $now.Artist
        $trackChanged = ($artKey -ne $script:LastArtKey)

        $titleText.Text  = $now.Title
        $artistText.Text = $now.Artist

        # Album line, overlay only - the tray card has no room for a third line.
        if ($script:ShowAlbum -and $now.Album) {
            $albumText.Text = $now.Album
            $albumText.Visibility = 'Visible'
        } else {
            $albumText.Visibility = 'Collapsed'
        }
        # SMTC already reports "Playing"/"Paused"/"Stopped" capitalised.
        $statusText.Text = $now.Status

        $trayTitle.Text  = $now.Title
        $trayArtist.Text = $now.Artist

        # Menu width is driven by the longest item, so both lines are capped.
        # The hover tooltip deliberately stays as the app name - the track is
        # already on these two menu lines, so repeating it there adds nothing.
        $menuTitle.Text     = Limit-Text $now.Title 40
        $menuArtist.Text    = Limit-Text $now.Artist 40
        $menuArtist.Visible = [bool]$now.Artist

        $geometry = $Glyphs[$now.Status]
        if ($geometry) {
            $parsed = [System.Windows.Media.Geometry]::Parse($geometry)
            $statusIcon.Data = $parsed
            $trayStatusIcon.Data = $parsed
            $statusIcon.Visibility = 'Visible'
            $trayStatusIcon.Visibility = 'Visible'
        } else {
            $statusIcon.Visibility = 'Collapsed'      # e.g. Changing / Closed
            $trayStatusIcon.Visibility = 'Collapsed'
        }

        if ($trackChanged) { $script:LastArtKey = $artKey }

        # Keyed on what's actually loaded, not on trackChanged: priming records the
        # current track at launch, so the first popup after a restart is a status
        # change with no track change - and would otherwise render an empty art box.
        if ($artKey -ne $script:LoadedArtKey) {
            $script:LoadedArtKey = $artKey
            $withArt = [NowPlaying]::Read($true)   # the expensive call - art included
            if ($withArt) {
                $bitmap = Convert-ToBitmap $withArt.Art
                $artBrush.ImageSource = $bitmap
                $trayArt.ImageSource  = $bitmap
            }
        }

        switch ($Mode) {
            'Tray'    { Show-TrayPopup }
            'Overlay' { Show-Overlay }
            'Both'    { Show-Overlay; if ($trackChanged) { Show-TrayPopup } }
        }
    } catch {
        # A session can vanish mid-poll (app closing); skip the tick. Anything else
        # is a real fault, so record it rather than failing silently forever.
        if ($env:NOWPLAYING_DEBUG) {
            "$(Get-Date -Format o)  $($_.Exception.GetType().Name): $($_.Exception.Message)" |
                Add-Content (Join-Path $here 'nowplaying-error.log')
        }
    }
}) | Out-Null

# --- Tray icon ------------------------------------------------------------

function New-AppIcon {
    # A beamed note on a gradient badge, drawn rather than shipped as an .ico so
    # the repo carries no binary asset and the icon can't go missing.
    #
    # The badge matters: a bare white glyph is invisible against a light taskbar,
    # because Windows does not invert tray icons for the active theme.
    $bitmap = New-Object System.Drawing.Bitmap 32, 32
    $gfx = [System.Drawing.Graphics]::FromImage($bitmap)
    $gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gfx.Clear([System.Drawing.Color]::Transparent)

    # Rounded-square badge with a blue -> purple diagonal gradient.
    $bounds = New-Object System.Drawing.Rectangle 1, 1, 30, 30
    $radius = 8
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc($bounds.X, $bounds.Y, $radius, $radius, 180, 90)
    $path.AddArc($bounds.Right - $radius, $bounds.Y, $radius, $radius, 270, 90)
    $path.AddArc($bounds.Right - $radius, $bounds.Bottom - $radius, $radius, $radius, 0, 90)
    $path.AddArc($bounds.X, $bounds.Bottom - $radius, $radius, $radius, 90, 90)
    $path.CloseFigure()
    $gradient = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        $bounds,
        [System.Drawing.Color]::FromArgb(255, 79, 123, 247),
        [System.Drawing.Color]::FromArgb(255, 150, 79, 247),
        45)
    $gfx.FillPath($gradient, $path)

    # Note: head, stem, beam, and the short second stem.
    $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    $gfx.FillEllipse($white, 8, 18, 9, 7)
    $gfx.FillRectangle($white, 15, 8, 2.5, 12)
    $gfx.FillRectangle($white, 15, 8, 8, 2.5)
    $gfx.FillRectangle($white, 21, 8, 2.5, 5)

    $white.Dispose(); $gradient.Dispose(); $path.Dispose(); $gfx.Dispose()
    $handle = $bitmap.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($handle)
    $bitmap.Dispose()
    return $icon
}

function Apply-Config {
    # Push freshly-read settings into the live objects. Anything consumed at show
    # time (anchors, offsets, gaps) needs nothing here - it's read on next use.
    $pollTimer.Interval      = [TimeSpan]::FromMilliseconds($script:PollMs)
    $hideTimer.Interval      = [TimeSpan]::FromMilliseconds($script:OverlayHoldMs)
    $trayHideTimer.Interval  = [TimeSpan]::FromMilliseconds($script:TrayHoldMs)

    $window.Content.LayoutTransform =
        New-Object System.Windows.Media.ScaleTransform($script:OverlayScale, $script:OverlayScale)
    $trayWindow.Content.LayoutTransform =
        New-Object System.Windows.Media.ScaleTransform($script:TrayScale, $script:TrayScale)

    # Un-pinning has to actively retire a card that is currently held open,
    # since nothing else would ever take it down.
    if (-not $script:trayPinned -and $trayWindow.Opacity -gt 0) {
        $trayHideTimer.Stop()
        $trayHideTimer.Start()
    }
    # Force a redraw on the next tick regardless of whether the track changed.
    $script:LastKey = $null
}

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = New-AppIcon
$notify.Text = 'NowPlayingOverlay'
$notify.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
# Title and artist on their own lines - one combined line makes the menu as wide
# as the longest track name, which gets unreasonable quickly.
$menuTitle          = $menu.Items.Add('Nothing playing')
$menuTitle.Enabled  = $false
$menuArtist         = $menu.Items.Add('')
$menuArtist.Enabled = $false
$menuArtist.Visible = $false
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$menuShow       = $menu.Items.Add('Show now')
$menuReload     = $menu.Items.Add('Reload config')
$menuRestart    = $menu.Items.Add('Restart')
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$menuExit       = $menu.Items.Add('Exit')
$notify.ContextMenuStrip = $menu

function Show-Current {
    if ($script:Mode -eq 'Overlay') { Show-Overlay } else { Show-TrayPopup }
}

$menuShow.Add_Click({ Show-Current })

# Left-click is the expected shortcut for a tray app's primary action; right-click
# still opens the menu via ContextMenuStrip, so the two don't collide.
$notify.Add_MouseClick({
    param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Current }
})

$menuReload.Add_Click({
    Read-Config
    Apply-Config
    $notify.ShowBalloonTip(2000, 'NowPlayingOverlay', 'Configuration reloaded.',
        [System.Windows.Forms.ToolTipIcon]::Info)
})

$menuRestart.Add_Click({
    # The launcher clears any running instance before starting a new one, so it
    # doubles as the restart path - including tearing down this process.
    Start-Process 'wscript.exe' -ArgumentList "`"$(Join-Path $root 'NowPlaying.vbs')`""
})

$menuExit.Add_Click({
    $notify.Visible = $false
    $notify.Dispose()
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
})

$pollTimer.Start()
[System.Windows.Threading.Dispatcher]::Run()

# Reached only after Exit; without this the icon lingers until hovered.
$notify.Visible = $false
$notify.Dispose()
Remove-Item $pidFile -ErrorAction SilentlyContinue


