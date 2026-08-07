// NowPlayingReader.cs
//
// Reads the current Windows media session (SMTC) and returns title, artist,
// playback status and raw album-art bytes.
//
// This lives in C# rather than PowerShell because PowerShell 5.1 cannot project
// the WinRT stream interfaces: IRandomAccessStreamWithContentType comes back as a
// bare System.__ComObject, so the album-art stream is unreadable from script.
// Compiled against Windows.winmd, the projection works normally.
//
// Built by build.ps1 into NowPlayingReader.dll.

using System;
using System.IO;
using System.Threading.Tasks;
using Windows.Media.Control;

public class NowPlaying
{
    public string Title = "";
    public string Artist = "";
    public string Album = "";
    public string Status = "";
    public string AppId = "";
    public byte[] Art = null;

    // No release year here on purpose: SMTC does not carry one. The complete set
    // it exposes is AlbumArtist, AlbumTitle, AlbumTrackCount, Artist, Genres,
    // PlaybackType, Subtitle, Thumbnail, Title and TrackNumber. The player can
    // only fill fields the API defines, so no media app can supply it either -
    // a year would have to come from an external lookup.

    /// <summary>Metadata only. Cheap enough to call on every poll tick.</summary>
    public static NowPlaying Read()
    {
        return Read(false);
    }

    /// <summary>
    /// Synchronous entry point for PowerShell. Returns null if nothing is playing.
    /// Album art is several hundred KB, so it is only fetched when includeArt is set -
    /// the caller asks for it when the track actually changes, not on every tick.
    /// </summary>
    public static NowPlaying Read(bool includeArt)
    {
        // Task.Run matters: the caller is the WPF dispatcher thread, which has a
        // SynchronizationContext. Awaiting directly would schedule the continuations
        // back onto that thread while Wait() is blocking it - a deadlock that shows up
        // as a silent timeout. Running on the thread pool keeps the awaits off the UI.
        Task<NowPlaying> task = Task.Run(() => ReadAsync(includeArt));
        return task.Wait(3000) ? task.Result : null;
    }

    static async Task<NowPlaying> ReadAsync(bool includeArt)
    {
        GlobalSystemMediaTransportControlsSessionManager manager =
            await GlobalSystemMediaTransportControlsSessionManager.RequestAsync().AsTask().ConfigureAwait(false);

        // Prefer Spotify when several apps publish at once; else whatever is current.
        GlobalSystemMediaTransportControlsSession session = null;
        foreach (GlobalSystemMediaTransportControlsSession candidate in manager.GetSessions())
        {
            if (candidate.SourceAppUserModelId != null &&
                candidate.SourceAppUserModelId.IndexOf("Spotify", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                session = candidate;
                break;
            }
        }
        if (session == null) session = manager.GetCurrentSession();
        if (session == null) return null;

        GlobalSystemMediaTransportControlsSessionMediaProperties props =
            await session.TryGetMediaPropertiesAsync().AsTask().ConfigureAwait(false);
        if (props == null) return null;

        NowPlaying result = new NowPlaying();
        result.Title  = props.Title ?? "";
        result.Artist = props.Artist ?? "";
        result.Album  = props.AlbumTitle ?? "";
        result.Status = session.GetPlaybackInfo().PlaybackStatus.ToString();
        result.AppId  = session.SourceAppUserModelId ?? "";

        if (includeArt && props.Thumbnail != null)
        {
            try
            {
                using (var stream = await props.Thumbnail.OpenReadAsync().AsTask().ConfigureAwait(false))
                using (var source = stream.AsStreamForRead())
                using (var buffer = new MemoryStream())
                {
                    source.CopyTo(buffer);
                    result.Art = buffer.ToArray();
                }
            }
            catch
            {
                // Art is decorative - a missing thumbnail must not break the overlay.
            }
        }

        return result;
    }
}

