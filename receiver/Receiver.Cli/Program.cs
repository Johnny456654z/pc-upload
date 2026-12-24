using Receiver.Core;

// Windowless receiver for the automated tests: Receiver.Cli <folder> <allowed file> <port> [--announce] [--allow]
// Without --allow, answer each iPhone by typing "allow" or "refuse".
if (args.Length < 3) { Console.Error.WriteLine("Usage: Receiver.Cli <folder> <allowed file> <port> [--announce] [--allow]"); return 2; }

var port = int.Parse(args[2]);
var book = new PairingBook(args[1]);
await using var server = new ReceiverServer(new ReceiverOptions(args[0], port, "Home PC"), book);
server.Store.FileSaved += f => Console.WriteLine($"saved {f.Folder}/{f.Name} {f.Size}");
await server.StartAsync();
using var mdns = args.Contains("--announce") ? new MdnsAdvertiser("Home PC", port) : null;
mdns?.Start();
Console.WriteLine("ready");

if (args.Contains("--allow"))
{
    while (true)
    {
        // Slow enough for the waiting screen to be seen.
        await Task.Delay(4000);
        if (book.Pending is not { } asking) continue;
        Console.WriteLine($"allowing {asking.Name}, code {asking.Code}");
        book.Answer(asking.Id, true);
    }
}
while (Console.ReadLine() is { } line)
{
    if (line == "pending") Console.WriteLine(book.Pending is { } p ? $"{p.Name}|{p.Code}" : "none");
    else if (book.Pending is { } asking) { book.Answer(asking.Id, line == "allow"); Console.WriteLine("ok"); }
    else Console.WriteLine("none");
}
return 0;
