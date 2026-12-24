using System.Globalization;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Receiver.Core;

/// <summary>What the iPhone's Photos app knows about a photo that isn't inside the photo file.</summary>
public sealed record PhotoDetails(string? Caption = null, List<string>? Keywords = null, int? Rating = null, bool? Favorite = null,
    List<string>? Albums = null, long? TakenMs = null, double? Latitude = null, double? Longitude = null, double? Altitude = null, bool? PlaceChanged = null)
{
    /// <summary>False when the photo file already says it all, so most photos get no extra file.</summary>
    public bool AddsSomething => !string.IsNullOrWhiteSpace(Caption) || Keywords is { Count: > 0 } || Rating is >= 1 and <= 5
        || Favorite == true || Albums is { Count: > 0 } || PlaceChanged == true;
}

/// <summary>
/// Writes those details to "IMG_1234.HEIC.xmp" beside the photo. That is the standard way to add details
/// without touching the original, and photo programs such as Lightroom and digiKam use such files.
/// </summary>
public static class Sidecar
{
    public const string Extension = ".xmp";
    private const string Maker = "PC Upload";
    private static readonly XNamespace X = "adobe:ns:meta/", Rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#", Dc = "http://purl.org/dc/elements/1.1/",
        Xmp = "http://ns.adobe.com/xap/1.0/", Exif = "http://ns.adobe.com/exif/1.0/", Photoshop = "http://ns.adobe.com/photoshop/1.0/",
        Ours = "https://github.com/Johnny456654z/pc-upload/ns/1.0/";

    /// <summary>True for a details file that sits beside its photo.</summary>
    public static bool Is(string path) => path.EndsWith(Extension, StringComparison.OrdinalIgnoreCase) && File.Exists(path[..^Extension.Length]);

    public static void Write(string photo, PhotoDetails? details)
    {
        if (details is not { AddsSomething: true }) return;
        var path = photo + Extension;
        var text = Build(details);
        if (File.Exists(path))
        {
            var now = File.ReadAllText(path);
            // Changed by another program since: that work isn't ours to replace.
            if (now == text || !now.Contains($"x:xmptk=\"{Maker}\"")) return;
        }
        var temporary = path + ".new";
        File.WriteAllText(temporary, text, new UTF8Encoding(false));
        File.Move(temporary, path, true);
    }

    /// <summary>The text somebody added to this photo, if any.</summary>
    public static string? Caption(string photo)
    {
        try
        {
            var path = photo + Extension;
            if (!File.Exists(path)) return null;
            return XDocument.Load(path).Descendants(Dc + "description").Descendants(Rdf + "li").FirstOrDefault()?.Value;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or XmlException) { return null; }
    }

    public static string Build(PhotoDetails d)
    {
        var about = new XElement(Rdf + "Description", new XAttribute(Rdf + "about", ""),
            new XAttribute(XNamespace.Xmlns + "dc", Dc), new XAttribute(XNamespace.Xmlns + "xmp", Xmp), new XAttribute(XNamespace.Xmlns + "exif", Exif),
            new XAttribute(XNamespace.Xmlns + "photoshop", Photoshop), new XAttribute(XNamespace.Xmlns + "pcupload", Ours));
        if (!string.IsNullOrWhiteSpace(d.Caption))
            about.Add(new XElement(Dc + "description", new XElement(Rdf + "Alt",
                new XElement(Rdf + "li", new XAttribute(XNamespace.Xml + "lang", "x-default"), Clean(d.Caption)))));
        if (d.Keywords is { Count: > 0 }) about.Add(new XElement(Dc + "subject", Bag(d.Keywords)));
        if (d.Rating is >= 1 and <= 5) about.Add(new XElement(Xmp + "Rating", d.Rating));
        if (d.Favorite == true) about.Add(new XElement(Ours + "Favorite", "True"));
        if (d.Albums is { Count: > 0 }) about.Add(new XElement(Ours + "Albums", Bag(d.Albums)));
        if (d.TakenMs is > 0 and < 253402300800000)
            about.Add(new XElement(Photoshop + "DateCreated", DateTimeOffset.FromUnixTimeMilliseconds(d.TakenMs.Value).ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture)));
        if (d.Latitude is >= -90 and <= 90 && d.Longitude is >= -180 and <= 180)
        {
            about.Add(new XElement(Exif + "GPSLatitude", Degrees(d.Latitude.Value, 'N', 'S')), new XElement(Exif + "GPSLongitude", Degrees(d.Longitude.Value, 'E', 'W')));
            if (d.Altitude is > -12000 and < 100000)
                about.Add(new XElement(Exif + "GPSAltitudeRef", d.Altitude < 0 ? 1 : 0),
                    new XElement(Exif + "GPSAltitude", $"{(long)Math.Round(Math.Abs(d.Altitude.Value) * 100)}/100"));
        }
        return new XElement(X + "xmpmeta", new XAttribute(XNamespace.Xmlns + "x", X), new XAttribute(X + "xmptk", Maker),
            new XElement(Rdf + "RDF", new XAttribute(XNamespace.Xmlns + "rdf", Rdf), about)).ToString();
    }

    private static XElement Bag(IEnumerable<string> words) => new(Rdf + "Bag", words.Select(w => new XElement(Rdf + "li", Clean(w))));

    private static string Degrees(double value, char positive, char negative)
    {
        var minutes = Math.Round(Math.Abs(value) * 60, 6);
        var whole = (int)(minutes / 60);
        return string.Create(CultureInfo.InvariantCulture, $"{whole},{minutes - whole * 60:0.000000}{(value < 0 ? negative : positive)}");
    }

    /// <summary>Some control characters can't be written in this kind of file at all.</summary>
    private static string Clean(string s)
    {
        var o = new StringBuilder(s.Length);
        for (var i = 0; i < s.Length; i++)
        {
            if (i + 1 < s.Length && XmlConvert.IsXmlSurrogatePair(s[i + 1], s[i])) o.Append(s[i]).Append(s[++i]);
            else if (XmlConvert.IsXmlChar(s[i])) o.Append(s[i]);
        }
        return o.ToString();
    }
}
