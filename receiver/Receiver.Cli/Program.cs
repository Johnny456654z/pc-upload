using Receiver.Core;

// Windowless receiver, used by the automated tests: Receiver.Cli <folder> <key> <port> [--announce]
if (args.Length < 3) { Console.Error.WriteLine("Usage: Receiver.Cli <folder> <key> <port> [--announce]"); return 2; }

var port = int.Parse(args[2]);
await using var server = new ReceiverServer(new ReceiverOptions(args[0], args[1], port, "Home PC"));
server.Store.FileSaved += f => Console.WriteLine($"saved {f.Folder}/{f.Name} {f.Size}");
await server.StartAsync();
using var mdns = args.Contains("--announce") ? new MdnsAdvertiser("Home PC", port) : null;
mdns?.Start();
Console.WriteLine("ready");

var stop = new TaskCompletionSource();
Console.CancelKeyPress += (_, e) => { e.Cancel = true; stop.TrySetResult(); };
await stop.Task;
return 0;
