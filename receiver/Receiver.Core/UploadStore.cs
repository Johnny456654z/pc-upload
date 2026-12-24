using System.Buffers;
using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Receiver.Core;

public sealed record BeginRequest(string Folder, string Name, long Size, string Sha256, long ModifiedMs, BatchProgress? Batch = null, PhotoDetails? Details = null, string? Caption = null);

/// <summary>How far along the phone says the whole upload is. Bytes is zero when the sizes weren't known in advance.</summary>
public sealed record BatchProgress(string Id, int Count, int Done, long Bytes, long DoneBytes);

/// <summary>The upload now arriving, and how much this PC had received in total when the phone last reported.</summary>
public sealed record Arriving(string Folder, BatchProgress Batch, long ReceivedThen);
public sealed record BeginResult(string Status, string Id, long Offset, string Name);
public sealed record FolderInfo(string Name, string Path, int Files, int Folders);
public sealed record SavedFile(string Folder, string Name, long Size, DateTime At);

/// <summary>
/// Files arrive in chunks into a hidden work folder, and only appear under their
/// real name once the whole file matches the checksum the phone sent.
/// </summary>
public sealed class UploadStore
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly ConcurrentDictionary<string, SemaphoreSlim> _locks = new();
    private readonly object _naming = new();
    private long _bytesReceived;

    public UploadStore(string mainFolder)
    {
        MainFolder = Path.GetFullPath(mainFolder);
        Directory.CreateDirectory(MainFolder);
        RemoveStaleParts();
    }

    public string MainFolder { get; }
    public long BytesReceived => Interlocked.Read(ref _bytesReceived);
    public event Action<SavedFile>? FileSaved;
    public Arriving? Arriving { get; private set; }

    private string Work => Path.Combine(MainFolder, PathRules.WorkFolder);
    private string PartPath(string id) => Path.Combine(Work, id + ".part");
    private string MetaPath(string id) => Path.Combine(Work, id + ".json");

    public long FreeBytes()
    {
        try { return new DriveInfo(MainFolder).AvailableFreeSpace; }
        catch { return 0; }
    }

    public List<FolderInfo> ListFolders(string relative)
    {
        var dir = PathRules.Resolve(MainFolder, relative);
        if (!Directory.Exists(dir)) throw new ReceiverException(404, "That folder no longer exists on the PC.");
        return new DirectoryInfo(dir).EnumerateDirectories("*", Visible)
            .Where(d => PathRules.IsSafeSegment(d.Name))
            .OrderBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase)
            .Select(d => new FolderInfo(d.Name, relative.Length == 0 ? d.Name : $"{relative}/{d.Name}",
                CountFiles(d.FullName), d.EnumerateDirectories("*", Visible).Count()))
            .ToList();
    }

    public int CountFiles(string fullPath) => Directory.EnumerateFiles(fullPath, "*", Visible).Count(f => !Sidecar.Is(f));

    public FolderInfo CreateFolder(string parent, string name)
    {
        var clean = PathRules.CleanName(name).TrimStart('.');
        if (!PathRules.IsSafeSegment(clean)) throw new ReceiverException(400, "That folder name isn't allowed.");
        var parentDir = PathRules.Resolve(MainFolder, parent);
        if (!Directory.Exists(parentDir)) throw new ReceiverException(404, "That folder no longer exists on the PC.");
        var full = Path.Combine(parentDir, clean);
        if (Directory.Exists(full)) throw new ReceiverException(409, $"There's already a folder called {clean}.");
        Directory.CreateDirectory(full);
        return new FolderInfo(clean, parent.Length == 0 ? clean : $"{parent}/{clean}", 0, 0);
    }

    public async Task<BeginResult> BeginAsync(BeginRequest r, CancellationToken ct)
    {
        if (r.Size < 0 || r.Sha256 is not { Length: 64 } || !r.Sha256.All(Uri.IsHexDigit))
            throw new ReceiverException(400, "The phone sent incomplete file details.");
        var original = PathRules.CleanName(r.Name);
        var request = r with { Batch = null, Name = PathRules.WithCaption(original, r.Caption ?? r.Details?.Caption), Caption = null, Sha256 = r.Sha256.ToLowerInvariant() };
        var dir = PathRules.Resolve(MainFolder, request.Folder);
        var id = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(
            $"{request.Folder}\n{request.Name}\n{request.Size}\n{request.Sha256}")))[..32];

        if (r.Batch is { Count: > 0 } batch) Arriving = new Arriving(request.Folder, batch, BytesReceived);

        using var _ = await LockAsync(id, ct);
        if (await FindExistingAsync(dir, original, request, ct) is { } existing)
        {
            // The photo is here already, but a caption may have been added since.
            if (request.Name != original) existing = Rename(dir, existing, request.Name);
            WriteDetails(Path.Combine(dir, existing), request.Details);
            return new BeginResult("have", id, request.Size, existing);
        }

        Directory.CreateDirectory(Work);
        try { File.SetAttributes(Work, File.GetAttributes(Work) | FileAttributes.Hidden); } catch { }
        var part = new FileInfo(PartPath(id));
        var offset = part.Exists ? part.Length : 0;
        if (offset > request.Size) { part.Delete(); offset = 0; }
        if (FreeBytes() < request.Size - offset + 200L * 1024 * 1024)
            throw new ReceiverException(507, "The PC doesn't have enough free space for this file.");
        await File.WriteAllTextAsync(MetaPath(id), JsonSerializer.Serialize(request, Json), ct);
        return new BeginResult("upload", id, offset, request.Name);
    }

    public async Task<long> WriteChunkAsync(string id, long offset, Stream body, string expectedSha, CancellationToken ct)
    {
        using var _ = await LockAsync(id, ct);
        var meta = await ReadMetaAsync(id, ct);
        await using var file = new FileStream(PartPath(id), FileMode.OpenOrCreate, FileAccess.Write, FileShare.Read, 1 << 20, true);
        if (offset != file.Length)
            throw new ReceiverException(409, "Resuming from a different point.", file.Length);
        file.Seek(offset, SeekOrigin.Begin);

        var buffer = ArrayPool<byte>.Shared.Rent(1 << 18);
        var kept = false;
        try
        {
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            int n;
            var written = offset;
            while ((n = await body.ReadAsync(buffer, ct)) > 0)
            {
                written += n;
                if (written > meta.Size) throw new ReceiverException(400, "The phone sent more data than expected.");
                hash.AppendData(buffer, 0, n);
                await file.WriteAsync(buffer.AsMemory(0, n), ct);
                Interlocked.Add(ref _bytesReceived, n);
            }
            if (!Convert.ToHexStringLower(hash.GetHashAndReset()).Equals(expectedSha, StringComparison.OrdinalIgnoreCase))
                throw new ReceiverException(422, "Part of the file was damaged on the way.");
            await file.FlushAsync(ct);
            kept = true;
            return written;
        }
        finally
        {
            // A half-received or damaged chunk is dropped so the next attempt starts clean.
            if (!kept) file.SetLength(offset);
            ArrayPool<byte>.Shared.Return(buffer);
        }
    }

    public async Task<string> FinishAsync(string id, CancellationToken ct)
    {
        using var _ = await LockAsync(id, ct);
        var meta = await ReadMetaAsync(id, ct);
        var part = PartPath(id);
        if (meta.Size == 0 && !File.Exists(part)) await File.WriteAllBytesAsync(part, [], ct);
        var length = File.Exists(part) ? new FileInfo(part).Length : 0;
        if (length != meta.Size) throw new ReceiverException(409, "The file isn't complete yet.", length);
        if (await HashFileAsync(part, ct) != meta.Sha256)
        {
            File.Delete(part);
            throw new ReceiverException(422, "The file didn't match the original, so it will be sent again.");
        }

        var dir = PathRules.Resolve(MainFolder, meta.Folder);
        Directory.CreateDirectory(dir);
        SetTimes(part, meta.ModifiedMs);
        string name;
        lock (_naming)
        {
            name = FreeName(dir, meta.Name);
            File.Move(part, Path.Combine(dir, name), overwrite: false);
        }
        File.Delete(MetaPath(id));
        FileSaved?.Invoke(new SavedFile(meta.Folder, name, meta.Size, DateTime.Now));
        WriteDetails(Path.Combine(dir, name), meta.Details);
        return name;
    }

    /// <summary>The photo itself is safe by now. If its text can't be saved the iPhone is told, and trying again sends only the text.</summary>
    private static void WriteDetails(string photo, PhotoDetails? details)
    {
        try { Sidecar.Write(photo, details); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) 
        {
            throw new ReceiverException(500, "The photo arrived, but its added text couldn't be saved on the PC. Try again.");
        }
    }

    /// <summary>The same file under its own name, a numbered one, or one with an earlier caption.</summary>
    private static async Task<string?> FindExistingAsync(string dir, string original, BeginRequest r, CancellationToken ct)
    {
        if (!Directory.Exists(dir)) return null;
        string stem = Path.GetFileNameWithoutExtension(original), ext = Path.GetExtension(original);
        var same = new DirectoryInfo(dir).EnumerateFiles(stem + "*" + ext)
            .Where(f => f.Length == r.Size && f.Extension.Equals(ext, StringComparison.OrdinalIgnoreCase)
                && Path.GetFileNameWithoutExtension(f.Name) is var s && (s.Length == stem.Length || s[stem.Length..].StartsWith(" (")))
            .OrderByDescending(f => PathRules.IsNumbered(f.Name, r.Name)).ToList();
        foreach (var file in same)
            if (await HashFileAsync(file.FullName, ct) == r.Sha256) return file.Name;
        return null;
    }

    /// <summary>Gives a photo that is already here its new caption, along with its details file.</summary>
    private string Rename(string dir, string from, string wanted)
    {
        if (PathRules.IsNumbered(from, wanted)) return from;
        lock (_naming)
        {
            var name = FreeName(dir, wanted);
            try
            {
                File.Move(Path.Combine(dir, from), Path.Combine(dir, name), overwrite: false);
                var details = Path.Combine(dir, from + Sidecar.Extension);
                if (File.Exists(details)) File.Move(details, Path.Combine(dir, name + Sidecar.Extension), overwrite: false);
                return name;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                throw new ReceiverException(500, "The photo is on the PC, but its name couldn't be changed. Close it there and try again.");
            }
        }
    }

    private static string FreeName(string dir, string wanted)
    {
        var n = 1;
        while (File.Exists(Path.Combine(dir, PathRules.Numbered(wanted, n)))) n++;
        return PathRules.Numbered(wanted, n);
    }

    private static async Task<string> HashFileAsync(string path, CancellationToken ct)
    {
        await using var s = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20,
            FileOptions.Asynchronous | FileOptions.SequentialScan);
        return Convert.ToHexStringLower(await SHA256.HashDataAsync(s, ct));
    }

    private async Task<BeginRequest> ReadMetaAsync(string id, CancellationToken ct)
    {
        if (id.Length != 32 || !id.All(Uri.IsHexDigit) || !File.Exists(MetaPath(id)))
            throw new ReceiverException(404, "This upload needs to start again.");
        return JsonSerializer.Deserialize<BeginRequest>(await File.ReadAllTextAsync(MetaPath(id), ct), Json)!;
    }

    private async Task<IDisposable> LockAsync(string id, CancellationToken ct)
    {
        var gate = _locks.GetOrAdd(id, _ => new SemaphoreSlim(1, 1));
        await gate.WaitAsync(ct);
        return new Releaser(gate);
    }

    private sealed class Releaser(SemaphoreSlim gate) : IDisposable
    {
        public void Dispose() => gate.Release();
    }

    private static void SetTimes(string path, long ms)
    {
        if (ms <= 0) return;
        try
        {
            var t = DateTimeOffset.FromUnixTimeMilliseconds(ms).UtcDateTime;
            File.SetCreationTimeUtc(path, t);
            File.SetLastWriteTimeUtc(path, t);
        }
        catch (Exception e) when (e is ArgumentException or IOException) { }
    }

    private void RemoveStaleParts()
    {
        if (!Directory.Exists(Work)) return;
        foreach (var f in new DirectoryInfo(Work).EnumerateFiles().Where(f => f.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-30)))
            try { f.Delete(); } catch (IOException) { }
    }

    private static readonly EnumerationOptions Visible = new()
    {
        IgnoreInaccessible = true,
        AttributesToSkip = FileAttributes.Hidden | FileAttributes.System
    };
}
