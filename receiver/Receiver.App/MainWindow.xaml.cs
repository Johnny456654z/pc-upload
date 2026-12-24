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
    private readonly PairingBook _book = new(AppSettings.AllowedPath);
    private PairRequest? _asking;
    private bool _toldAboutTray;

    public event Action? HiddenToTray;
    /// <summary>An iPhone is asking to be allowed.</summary>
    public event Action? NeedsAttention;
    public bool NeedsFolder => string.IsNullOrWhiteSpace(_settings.MainFolder);

    public MainWindow()
    {
        InitializeComponent();
        Recent.ItemsSource = _recent;
        AutoStart.IsChecked = AppSettings.StartsWithWindows;
        _timer.Tick += (_, _) => Refresh();
        ShowSetup();
        ShowDevices();
    }

    public async Task StartReceiverAsync()
    {
        await StopReceiverAsync();
        ShowSetup();
        if (NeedsFolder) return;
        try
        {
            _server = new ReceiverServer(new ReceiverOptions(_settings.MainFolder, _settings.Port, _settings.PcName), _book);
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
        ShowQuestion(_book.Pending);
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

    private void ShowQuestion(PairRequest? request)
    {
        if (request == _asking) return;
        _asking = request;
        Question.Visibility = request is null ? Visibility.Collapsed : Visibility.Visible;
        if (request is null) return;
        QuestionTitle.Text = $"Allow {request.Name}?";
        QuestionCode.Text = request.Code;
        NeedsAttention?.Invoke();
        // Windows may only flash the taskbar button; staying on top for a moment makes sure it's seen.
        Topmost = true;
        Topmost = false;
    }

    private void AllowDevice(object sender, RoutedEventArgs e) => Answer(true);
    private void RefuseDevice(object sender, RoutedEventArgs e) => Answer(false);

    private void Answer(bool allow)
    {
        if (_asking is { } request) _book.Answer(request.Id, allow);
        ShowQuestion(null);
        ShowDevices();
    }

    private void ShowDevices()
    {
        var devices = _book.Devices;
        Devices.ItemsSource = devices;
        NoDevices.Visibility = devices.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RemoveDevice(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { DataContext: AllowedDevice device }) return;
        if (MessageBox.Show(this, $"{device.Name} will have to ask again before it can send.", $"Remove {device.Name}?",
                MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
        _book.Remove(device.Id);
        ShowDevices();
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
