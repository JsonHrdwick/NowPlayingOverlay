@{
    # ---------------------------------------------------------------------
    # NowPlaying overlay configuration - TEMPLATE
    #
    # Copy this to NowPlaying.config.psd1 and edit that copy; the real config
    # is gitignored so your settings never show up as repository changes.
    # The script also copies it for you on first run if it's missing.
    #
    # Edit values, then use "Reload config" on the tray icon - most settings
    # apply live, without a restart.
    #
    # Anything omitted falls back to the built-in default shown in brackets.
    # ---------------------------------------------------------------------

    # Which surface shows the current track. [Tray]
    #   Tray    - only the compact popup beside the taskbar notification area
    #   Overlay - only the large card, positioned by OverlayAnchor below
    #   Both    - Overlay for every trigger, Tray additionally on track change
    Mode = 'Tray'

    # How often to sample Windows' media session, in milliseconds. [350]
    # Lower feels snappier; higher is marginally cheaper. Below ~150 is pointless.
    PollMs = 350


    # ---- Large overlay card ---------------------------------------------

    # Which part of the screen it anchors to. [TopLeft]
    # One of: TopLeft, TopCenter, TopRight,
    #         BottomLeft, BottomCenter, BottomRight,
    #         Center
    #
    # The offsets below are insets measured from whichever edges the anchor
    # implies, so the card stays put across resolution and monitor changes.
    # Centered axes ignore their offset.
    OverlayAnchor = 'TopLeft'

    # Inset from the anchored left/right edge, in pixels. [24]
    OverlayOffsetX = 24

    # Inset from the anchored top/bottom edge, in pixels. [24]
    OverlayOffsetY = 24

    # Size multiplier. 1.0 is the base layout; 1.5 is roughly half again. [1.5]
    OverlayScale = 1.5

    # How long the card stays up before fading, in milliseconds. [3000]
    OverlayHoldMs = 3000

    # Show the album on a third line, under the artist. [$false]
    #
    # Overlay only - the tray card is sized to sit inside the taskbar and has no
    # room for another line.
    #
    # Album name only, with no release year: Windows' media session has no field
    # for one, so no media app can supply it. A year would need an external
    # lookup such as MusicBrainz.
    ShowAlbum = $false


    # ---- Tray popup ------------------------------------------------------

    # The tray popup deliberately has no anchor setting: it locates the
    # notification area every time it appears and right-aligns against it, so it
    # tracks correctly as tray icons come and go.

    # Gap between the popup and the first tray icon, in pixels. [8]
    TrayGap = 8

    # Size multiplier. Sized by default to sit inside a 48px taskbar. [1.0]
    TrayScale = 1.0

    # How long the popup stays up before fading, in milliseconds. [4000]
    # Ignored when TrayAlwaysVisible is $true.
    TrayHoldMs = 4000

    # Keep the tray card on screen permanently instead of fading it. [$false]
    #
    # It appears as soon as the script starts, updates in place as tracks change,
    # and never hides. It re-anchors itself every poll, so it keeps its position
    # as tray icons come and go, and stays above the taskbar.
    #
    # Has no effect when Mode is 'Overlay', which never uses the tray card.
    TrayAlwaysVisible = $false
}
