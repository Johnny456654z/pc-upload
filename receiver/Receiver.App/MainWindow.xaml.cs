using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using Receiver.Core;

namespace Receiver.App;

public sealed record RecentRow(string Name, string Folder, string SizeText);

public partial class MainWindow : Window
{
    private static readonly Brush Good = new SolidColorBrush(Color.FromRgb(0x1A, 0x9E, 0x72));
    private static readonly Brush Bad = new SolidColorBrush(Color.FromRgb(0xD6, 0x45, 0x45));
    private readonly AppSettings _settings = AppSettings.Load();
    private readonly ObservableCollection<RecentRow> _recent = [];
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private ReceiverServer? _server;
    private MdnsAdvertiser? _mdns;
    private long _lastBytes;
    private double _speed;
    private int _savedCount;
    private bool _keyShown, _toldAboutTray;

    public event Action? HiddenToTray;
    public bool NeedsFolder => string.IsNullOrWhiteSpace(_settings.MainFolder);

    public MainWindow()
    {
        InitializeComponent();
        Recent.ItemsSource = _recent;
        AutoStart.IsChecked = AppSettings.StartsWithWindows;
        _timer.Tick += (_, _) => Refresh();
        ShowSetup();
        ShowKeyText();
    }

    public async Task StartReceiverAsync()
    {
        await StopReceiverAsync();
        ShowSetup();
        if (NeedsFolder) return;
        try
        {
            _server = new ReceiverServer(new ReceiverOptions(_settings.MainFolder, _settings.Key, _settings.Port, _settings.PcName));
            _server.Store.FileSaved += f => Dispatcher.BeginInvoke(() => OnSaved(f));
            await _server.StartAsync();
            _settings.Save();
            _mdns = new MdnsAdvertiser(_settings.PcName, _settings.Port);
            _mdns.Start();
            _lastBytes = 0;
            _timer.Start();
            Refresh();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            await StopReceiverAsync();
            Dot.Fill = Bad;
            Status.Text = "Not receiving";
            StatusDetail.Text = Directory.Exists(_settings.MainFolder)
                ? $"Another program may be using port {_settings.Port}, or this folder can't be written to."
                : "The main folder can't be found. Reconnect the drive or choose another folder.";
        }
    }

    public async Task StopReceiverAsync()
    {
        _timer.Stop();
        _mdns?.Dispose();
        _mdns = null;
        if (_server is not null) await _server.DisposeAsync();
        _server = null;
    }

    private void ShowSetup()
    {
        Welcome.Visibility = NeedsFolder ? Visibility.Visible : Visibility.Collapsed;
        Main.Visibility = NeedsFolder ? Visibility.Collapsed : Visibility.Visible;
        FolderText.Text = _settings.MainFolder;
        FolderText.ToolTip = _settings.MainFolder;
    }

    private void Refresh()
    {
        if (_server is null) return;
        var bytes = _server.Store.BytesReceived;
        _speed = _speed * 0.5 + (bytes - _lastBytes) * 0.5;
        _lastBytes = bytes;
        var receiving = _speed > 20_000;
        Dot.Fill = Good;
        Status.Text = receiving ? $"Receiving at {Size(_speed)}/s" : "Ready";
        var seen = _server.LastSeen is { } t && DateTime.UtcNow - t < TimeSpan.FromSeconds(40);
        var saved = _savedCount == 0 ? "" : $", {_savedCount:N0} saved since opening";
        StatusDetail.Text = (seen ? "iPhone connected" : "Waiting for your iPhone") + saved
                            + $". {Size(_server.Store.FreeBytes())} free.";
        var ips = MdnsAdvertiser.LocalAddresses().Take(3).Select(a => _settings.Port == 47800 ? a.ToString() : $"{a}:{_settings.Port}").ToList();
        AddressText.Text = ips.Count == 0 ? "Not connected to a network" : string.Join("  or  ", ips);
    }

    private void OnSaved(SavedFile f)
    {
        _savedCount++;
        NothingYet.Visibility = Visibility.Collapsed;
        _recent.Insert(0, new RecentRow(f.Name, f.Folder.Replace("/", " › "), Size(f.Size)));
        while (_recent.Count > 100) _recent.RemoveAt(100);
    }

    private static string Size(double b) => b switch
    {
        >= 1e12 => $"{b / 1e12:0.0} TB",
        >= 1e9 => $"{b / 1e9:0.0} GB",
        >= 1e6 => $"{b / 1e6:0.0} MB",
        _ => $"{Math.Max(0, b) / 1e3:0} KB"
    };

    private async void ChooseFolder(object sender, RoutedEventArgs e)
    {
        var d = new OpenFolderDialog { Title = "Choose the main folder" };
        if (Directory.Exists(_settings.MainFolder)) d.InitialDirectory = _settings.MainFolder;
        if (d.ShowDialog(this) != true) return;
        _settings.MainFolder = d.FolderName;
        await StartReceiverAsync();
    }

    private void OpenFolder(object sender, RoutedEventArgs e)
    {
        if (Directory.Exists(_settings.MainFolder))
            Process.Start(new ProcessStartInfo(_settings.MainFolder) { UseShellExecute = true });
    }

    private void ToggleKey(object sender, RoutedEventArgs e) { _keyShown = !_keyShown; ShowKeyText(); }

    private void ShowKeyText()
    {
        KeyText.Text = _keyShown ? _settings.Key : "••••-••••-••••-••••-••••";
        ShowKey.Content = _keyShown ? "Hide" : "Show";
    }

    private void ToggleAutoStart(object sender, RoutedEventArgs e) => AppSettings.StartsWithWindows = AutoStart.IsChecked == true;

    protected override void OnClosing(CancelEventArgs e)
    {
        e.Cancel = true;
        Hide();
        if (_toldAboutTray) return;
        _toldAboutTray = true;
        HiddenToTray?.Invoke();
    }
}
