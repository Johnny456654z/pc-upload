using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Windows.Media.Imaging;

namespace Receiver.App;

public sealed record FolderRow(string Name, string Path, int Files);

/// <summary>One photo, video or folder in the grid. Its picture is loaded when it first comes on screen.</summary>
public sealed class Tile(string path, bool isFolder, DateTime taken) : INotifyPropertyChanged
{
    private static readonly HashSet<string> Videos = new(StringComparer.OrdinalIgnoreCase) { ".mov", ".mp4", ".m4v", ".avi", ".mkv", ".3gp" };
    // Enough for several screens. Keeping every picture of a huge folder would fill the memory.
    private const int Kept = 300;
    private static readonly LinkedList<Tile> Loaded = new();
    private static readonly Stack<Tile> Wanted = new();
    private static int _working;

    private BitmapSource? _picture;
    private bool _asked;

    public string Path { get; } = path;
    public string Name { get; } = System.IO.Path.GetFileName(path);
    public bool IsFolder { get; } = isFolder;
    public DateTime Taken { get; } = taken;
    public bool IsVideo { get; } = !isFolder && Videos.Contains(System.IO.Path.GetExtension(path));
    public string Length { get; private set; } = "";
    /// <summary>The name, and the text added on the iPhone under it.</summary>
    public string Tip { get; private set; } = System.IO.Path.GetFileName(path);
    /// <summary>Shown only when there's no picture to show.</summary>
    public string Label => IsFolder || (_asked && _picture is null) ? Name : "";

    public event PropertyChangedEventHandler? PropertyChanged;

    public BitmapSource? Picture
    {
        get
        {
            if (!_asked && !IsFolder)
            {
                _asked = true;
                Wanted.Push(this); // The latest asked for is what's on screen now.
                Work();
            }
            return _picture;
        }
    }

    private static async void Work()
    {
        if (_working >= 4) return;
        _working++;
        while (Wanted.TryPop(out var tile))
        {
            var (picture, length, caption) = await Task.Run(() =>
                (FilePicture.Load(tile.Path), tile.IsVideo ? FilePicture.Length(tile.Path) : null, Receiver.Core.Sidecar.Caption(tile.Path)));
            tile.Tip = string.IsNullOrWhiteSpace(caption) ? tile.Name : $"{caption}\n\n{tile.Name}";
            tile._picture = picture;
            tile.Length = length is { } l ? l.ToString(l.TotalHours >= 1 ? @"h\:mm\:ss" : @"m\:ss") : tile.IsVideo ? "Video" : "";
            tile.PropertyChanged?.Invoke(tile, new PropertyChangedEventArgs(null));
            Loaded.AddLast(tile);
            if (Loaded.Count <= Kept) continue;
            var oldest = Loaded.First!.Value;
            Loaded.RemoveFirst();
            oldest._picture = null;
            oldest._asked = false;
        }
        _working--;
    }
}

/// <summary>What's inside one folder, as rows of tiles so that only the visible ones are built.</summary>
public sealed class FolderContents
{
    private Dictionary<string, Tile> _known = new(StringComparer.OrdinalIgnoreCase);
    private List<Tile> _tiles = [];
    private int _columns = 4;

    public ObservableCollection<Tile[]> Rows { get; } = [];
    public string Path { get; private set; } = "";
    public int Files { get; private set; }

    public async Task ReadAsync(string path)
    {
        if (path != Path) { Path = path; _known = new(StringComparer.OrdinalIgnoreCase); _tiles = []; Rows.Clear(); Files = 0; }
        var known = _known;
        var found = await Task.Run(() => Find(path, known));
        if (path != Path) return;
        _tiles = found;
        _known = found.ToDictionary(t => t.Path, StringComparer.OrdinalIgnoreCase);
        Files = found.Count(t => !t.IsFolder);
        Arrange();
    }

    public void SetColumns(int columns)
    {
        if (columns == _columns) return;
        _columns = columns;
        Arrange();
    }

    private void Arrange()
    {
        // Only rows that changed are replaced, so the place you scrolled to stays put.
        var rows = _tiles.Chunk(_columns).ToList();
        for (var i = 0; i < rows.Count; i++)
        {
            if (i >= Rows.Count) Rows.Add(rows[i]);
            else if (!Rows[i].SequenceEqual(rows[i])) Rows[i] = rows[i];
        }
        while (Rows.Count > rows.Count) Rows.RemoveAt(Rows.Count - 1);
    }

    private static List<Tile> Find(string path, Dictionary<string, Tile> known)
    {
        try
        {
            return [.. new DirectoryInfo(path).EnumerateFileSystemInfos().Where(IsVisible)
                .Select(i => known.GetValueOrDefault(i.FullName) ?? new Tile(i.FullName, i is DirectoryInfo, i.LastWriteTimeUtc))
                .OrderByDescending(t => t.IsFolder).ThenByDescending(t => t.IsFolder ? default : t.Taken).ThenBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase)];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
    }

    public static bool IsVisible(FileSystemInfo i) => !i.Name.StartsWith('.') && (i.Attributes & (FileAttributes.Hidden | FileAttributes.System)) == 0
        && !Receiver.Core.Sidecar.Is(i.FullName);

    public static List<FolderRow> Folders(string main)
    {
        try
        {
            return [.. new DirectoryInfo(main).EnumerateDirectories().Where(IsVisible)
                .OrderBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase).Select(d => new FolderRow(d.Name, d.FullName, Count(d)))];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
    }

    private static int Count(DirectoryInfo folder)
    {
        try { return folder.EnumerateFiles().Count(IsVisible); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return 0; }
    }
}
