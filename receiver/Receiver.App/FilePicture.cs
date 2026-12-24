using System.Numerics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Receiver.App;

/// <summary>Small pictures of files, from Windows itself, so anything Explorer can preview works here.</summary>
public static class FilePicture
{
    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItemImageFactory
    {
        [PreserveSig] int GetImage(System.Drawing.Size size, int flags, out IntPtr bitmap);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(string path, IntPtr context, in Guid id, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory item);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr handle);

    /// <summary>Null when Windows has no preview for this kind of file.</summary>
    public static BitmapSource? Load(string path, int size = 256)
    {
        try
        {
            SHCreateItemFromParsingName(System.IO.Path.GetFullPath(path), IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out var item);
            const int thumbnailOnly = 8, biggerIsFine = 1;
            if (item.GetImage(new System.Drawing.Size(size, size), thumbnailOnly | biggerIsFine, out var handle) != 0) return null;
            try
            {
                var picture = System.Windows.Interop.Imaging.CreateBitmapSourceFromHBitmap(handle, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                picture.Freeze();
                return picture;
            }
            finally { DeleteObject(handle); }
        }
        catch (Exception) { return null; } // A missing preview must never disturb receiving.
    }

    [StructLayout(LayoutKind.Sequential)] private struct Key { public Guid Format; public int Id; }
    [StructLayout(LayoutKind.Sequential)] private struct Value { public ushort Kind; public ushort A, B, C; public long Number; public IntPtr More; }
    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out Key key);
        [PreserveSig] int GetValue(in Key key, out Value value);
    }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHGetPropertyStoreFromParsingName(string path, IntPtr context, int flags, in Guid id, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);

    /// <summary>How long a video is, or null when Windows can't tell.</summary>
    public static TimeSpan? Length(string path)
    {
        try
        {
            SHGetPropertyStoreFromParsingName(System.IO.Path.GetFullPath(path), IntPtr.Zero, 0, typeof(IPropertyStore).GUID, out var store);
            var duration = new Key { Format = new Guid("64440490-4C8B-11D1-8B70-080036B11A03"), Id = 3 };
            const ushort unsigned64 = 21;
            return store.GetValue(duration, out var value) == 0 && value.Kind == unsigned64 && value.Number > 0 ? TimeSpan.FromTicks(value.Number) : null;
        }
        catch (Exception) { return null; }
    }

    /// <summary>Eight colours from the bottom of the photo to the top, made richer because averages come out dull.</summary>
    public static Vector3[] Colours(BitmapSource picture)
    {
        var source = new FormatConvertedBitmap(picture, PixelFormats.Bgr32, null, 0);
        int w = source.PixelWidth, h = source.PixelHeight;
        var pixels = new byte[w * h * 4];
        source.CopyPixels(pixels, w * 4, 0);
        float[] depth = [0.12f, 0.45f, 0.85f, 1.15f, 1.1f, 0.9f, 0.5f, 0.18f];
        var stops = new Vector3[8];
        for (var i = 0; i < 8; i++)
        {
            int from = (7 - i) * h / 8, to = Math.Max(from + 1, (8 - i) * h / 8);
            var sum = Vector3.Zero;
            for (var y = from; y < Math.Min(to, h); y++)
                for (var x = 0; x < w; x++)
                    sum += new Vector3(pixels[(y * w + x) * 4 + 2], pixels[(y * w + x) * 4 + 1], pixels[(y * w + x) * 4]);
            var c = sum / (Math.Max(1, (Math.Min(to, h) - from) * w) * 255f);
            var grey = (c.X + c.Y + c.Z) / 3;
            stops[i] = Vector3.Clamp((new Vector3(grey) + (c - new Vector3(grey)) * 1.7f) * (0.55f / Math.Max(grey, 0.3f)) * depth[i], Vector3.Zero, Vector3.One);
        }
        return stops;
    }
}
