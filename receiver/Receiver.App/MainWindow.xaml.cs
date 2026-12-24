using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using Receiver.Core;

namespace Receiver.App;

public partial class MainWindow : Window
{
    public static readonly DependencyProperty TileSizeProperty = DependencyProperty.Register(nameof(TileSize), typeof(double), typeof(MainWindow), new PropertyMetadata(240.0));
    public double TileSize { get => (double)GetValue(TileSizeProperty); set => SetValue(TileSizeProperty, value); }

    private readonly AppSettings _settings = AppSettings.Load();
    private readonly PairingBook _book = new(AppSettings.AllowedPath);
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly ObservableCollection<FolderRow> _folders = [];
    private readonly FolderContents _contents = new();
    private ReceiverServer? _server;
    private MdnsAdvertiser? _mdns;
    private bool _blocked;
    private DateTime _firewallRead;
    private PairRequest? _asking;
    private long _lastBytes;
    private double _speed;
    private DateTime _lastArrival, _foldersRead;
    private bool _readingFolders, _loadingColours, _toldAboutTray;
    /// <summary>The folder on screen, or null on the home screen.</summary>
    private string? _open;

    public event Action? HiddenToTray;
    /// <summary>An iPhone is asking to be allowed.</summary>
    public event Action? NeedsAttention;
    public bool NeedsFolder => string.IsNullOrWhiteSpace(_settings.MainFolder);

    public MainWindow()
    {
        InitializeComponent();
        FolderList.ItemsSource = _folders;
        Photos.ItemsSource = _contents.Rows;
        AutoStart.IsChecked = AppSettings.StartsWithWindows;
        _timer.Tick += (_, _) => Refresh();
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && _asking is null && !_blocked) ClosePanel(this, e); };
        ShowSetup();
        ShowDevices();
    }

    // Receiving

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
            _foldersRead = default;
            CheckFirewall();
            _timer.Start();
            Refresh();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            await StopReceiverAsync();
            Status.Text = "Not receiving";
            StatusDetail.Text = Directory.Exists(_settings.MainFolder)
                ? $"Another program may be using port {_settings.Port}, or this folder can't be written to."
                : "The main folder can't be found. Reconnect the drive or choose another folder.";
            PhoneText.Text = "Not receiving";
            PhoneDetail.Text = "See Home";
        }
    }

    private void CheckFirewall()
    {
        _firewallRead = DateTime.UtcNow;
        _blocked = Firewall.IsBlocking(_settings.Port);
    }

    /// <summary>Nothing can arrive until this is answered, so it stays in front of everything.</summary>
    private void ShowBlocked()
    {
        var showing = Blocked.Visibility == Visibility.Visible;
        if (_blocked == showing) return;
        if (!_blocked)
        {
            Blocked.Visibility = Visibility.Collapsed;
            if (_asking is null) Veil.Visibility = Visibility.Collapsed;
            return;
        }
        BlockedDetail.Text = "Windows Firewall is blocking it, so PC Upload can't work yet. Press Allow, then Yes when Windows asks. You only need to do this once.";
        ShowPanel(Blocked);
        NeedsAttention?.Invoke();
        FirewallButton.Focus();
    }

    private async void AllowInFirewall(object sender, RoutedEventArgs e)
    {
        FirewallButton.IsEnabled = false;
        await Firewall.AskWindowsAsync(_settings.Port);
        FirewallButton.IsEnabled = true;
        CheckFirewall();
        if (_blocked) BlockedDetail.Text = "It's still blocked. Press Allow again, and choose Yes when Windows asks. PC Upload can't receive anything without it.";
        Refresh();
    }

    public async Task StopReceiverAsync()
    {
        _timer.Stop();
        _mdns?.Dispose();
        _mdns = null;
        if (_server is not null) await _server.DisposeAsync();
        _server = null;
    }

    private void Refresh()
    {
        if (_server is null) return;
        ShowQuestion(_book.Pending);
        var store = _server.Store;
        var bytes = store.BytesReceived;
        _speed = _speed * 0.6 + (bytes - _lastBytes) * 0.4;
        if (bytes != _lastBytes) _lastArrival = DateTime.UtcNow;
        _lastBytes = bytes;
        // Stays for a moment after the last file, so it doesn't flicker between photos.
        var receiving = DateTime.UtcNow - _lastArrival < TimeSpan.FromSeconds(4);
        var seen = _server.LastSeen is { } t && DateTime.UtcNow - t < TimeSpan.FromSeconds(40);

        PhoneText.Text = _book.Devices.Count == 0 ? "No iPhone yet" : "Your iPhone";
        PhoneDetail.Text = receiving ? "Sending" : seen ? "Connected" : "Waiting for it";
        FreeText.Text = Size(store.FreeBytes());
        foreach (var chrome in new[] { Chrome, SmallChrome }) chrome.Shape = receiving ? ChromeShape.Receiving : ChromeShape.Ready;
        foreach (var chrome in new[] { Chrome, SmallChrome, ProgressChrome })
        {
            chrome.Busy = receiving;
            if (!receiving) chrome.SetColours(null);
        }
        if (receiving) ShowProgress(store.Arriving, bytes);
        else
        {
            Status.Text = _blocked ? "One more step" : "Ready";
            StatusDetail.Text = _blocked ? "Allow your iPhone to connect to this PC" : "Open PC Upload on your iPhone and pick a folder";
        }
        // A phone that gets through is the best proof that nothing blocks it.
        if (seen) _blocked = false;
        else if (DateTime.UtcNow - _firewallRead > TimeSpan.FromSeconds(5)) CheckFirewall();
        ShowBlocked();
        Progress.Visibility = receiving ? Visibility.Visible : Visibility.Collapsed;

        var ips = MdnsAdvertiser.LocalAddresses().Take(3).Select(a => _settings.Port == 47800 ? a.ToString() : $"{a}:{_settings.Port}").ToList();
        AddressText.Text = ips.Count == 0 ? "Not connected to a network" : string.Join("  or  ", ips);
        if (IsVisible && DateTime.UtcNow - _foldersRead > TimeSpan.FromSeconds(receiving ? 2 : 5)) ReadFolders();
    }

    private void ShowProgress(Arriving? now, long received)
    {
        var speed = $"{Size(_speed)}/s";
        if (now is null)
        {
            Status.Text = speed;
            StatusDetail.Text = ProgressTitle.Text = "Receiving";
            ProgressDetail.Text = speed;
            ProgressPercent.Text = "";
            Bar.Visibility = Visibility.Collapsed;
            return;
        }
        var b = now.Batch;
        var have = b.DoneBytes + received - now.ReceivedThen;
        var share = Math.Clamp(b.Bytes > 0 ? (double)have / b.Bytes : (double)b.Done / b.Count, 0, 1);
        var finished = share > 0.998;
        var left = b.Bytes > 0 && _speed > 50_000 && !finished ? TimeLeft((b.Bytes - have) / _speed) : "";
        var folder = now.Folder.Split('/')[^1];
        // Counts the one arriving now.
        var count = $"{Math.Min(b.Done + 1, b.Count):N0} of {b.Count:N0}";
        ProgressTitle.Text = finished ? $"{b.Count:N0} received" : $"Receiving {count}" + (_open is not null && IsOpen(now.Folder) ? "" : $" to {folder}");
        ProgressDetail.Text = speed + left;
        Status.Text = ProgressPercent.Text = finished ? "100%" : $"{Math.Floor(share * 100)}%";
        StatusDetail.Text = finished ? $"{b.Count:N0} received in {folder}" : $"Receiving {count} to {folder}, {speed}{left}";
        Bar.Visibility = Visibility.Visible;
        BarFill.Width = Bar.ActualWidth * share;
    }

    private bool IsOpen(string folder) =>
        string.Equals(Path.GetFullPath(Path.Combine([_settings.MainFolder, .. folder.Split('/')])), _open, StringComparison.OrdinalIgnoreCase);

    private static string TimeLeft(double seconds) => seconds switch
    {
        < 60 => ", under a minute left",
        < 3600 => $", about {Math.Round(seconds / 60)} min left",
        _ => $", about {seconds / 3600:0.#} hours left"
    };

    private async void OnSaved(SavedFile f)
    {
        _lastArrival = DateTime.UtcNow;
        foreach (var chrome in new[] { Chrome, SmallChrome, ProgressChrome }) chrome.AddDrop();
        // One at a time. When hundreds arrive quickly, some just don't change the colours.
        if (_loadingColours || !IsVisible) return;
        _loadingColours = true;
        var path = Path.Combine([_settings.MainFolder, .. f.Folder.Split('/'), f.Name]);
        var colours = await Task.Run(() => FilePicture.Load(path, 64) is { } picture ? FilePicture.Colours(picture) : null);
        _loadingColours = false;
        if (colours is null) return;
        foreach (var chrome in new[] { Chrome, SmallChrome, ProgressChrome }) chrome.SetColours(colours);
    }

    private static string Size(double b) => b switch
    {
        >= 1e12 => $"{b / 1e12:0.0} TB",
        >= 1e10 => $"{b / 1e9:0} GB",
        >= 1e9 => $"{b / 1e9:0.0} GB",
        >= 1e7 => $"{b / 1e6:0} MB",
        >= 1e6 => $"{b / 1e6:0.0} MB",
        _ => $"{Math.Max(0, b) / 1e3:0} KB"
    };

    // Folders

    private void ShowSetup()
    {
        Welcome.Visibility = NeedsFolder ? Visibility.Visible : Visibility.Collapsed;
        Main.Visibility = NeedsFolder ? Visibility.Collapsed : Visibility.Visible;
        FolderText.Text = NeedsFolder ? "" : Path.GetFullPath(_settings.MainFolder);
        FolderText.ToolTip = FolderText.Text;
    }

    private async void ReadFolders()
    {
        if (_readingFolders) return;
        _readingFolders = true;
        var main = Path.GetFullPath(_settings.MainFolder);
        var rows = await Task.Run(() => FolderContents.Folders(main));
        if (_open is { } open) await ShowContents(open);
        _foldersRead = DateTime.UtcNow;
        _readingFolders = false;
        if (rows.SequenceEqual(_folders)) return;
        for (var i = 0; i < rows.Count; i++)
        {
            if (i >= _folders.Count) _folders.Add(rows[i]);
            else if (_folders[i] != rows[i]) _folders[i] = rows[i];
        }
        while (_folders.Count > rows.Count) _folders.RemoveAt(_folders.Count - 1);
    }

    private async Task ShowContents(string path)
    {
        await _contents.ReadAsync(path);
        if (_open != path) return;
        InsideDetail.Text = _contents.Files == 1 ? "1 item" : $"{_contents.Files:N0} items";
        Empty.Visibility = _contents.Rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void GoHome(object sender, RoutedEventArgs e)
    {
        if (!IsInitialized) return;
        _open = null;
        HomeButton.IsChecked = true;
        Inside.Visibility = Visibility.Collapsed;
        Home.Visibility = Visibility.Visible;
    }

    private void GoFolder(object sender, RoutedEventArgs e)
    {
        // Marking the row again after it's rebuilt must not leave a folder inside it.
        if (sender is FrameworkElement { DataContext: FolderRow row } && !IsInside(row)) Show(row.Path);
    }

    private async void Show(string path)
    {
        _open = path;
        InsideTitle.Text = Path.GetFileName(path);
        InsideDetail.Text = "";
        Empty.Visibility = Visibility.Collapsed;
        BackButton.Visibility = IsTop(path) ? Visibility.Collapsed : Visibility.Visible;
        Home.Visibility = Visibility.Collapsed;
        Inside.Visibility = Visibility.Visible;
        await ShowContents(path);
    }

    private bool IsTop(string path) =>
        string.Equals(Path.GetDirectoryName(path), Path.GetFullPath(_settings.MainFolder).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

    private void GoUp(object sender, RoutedEventArgs e)
    {
        if (_open is { } path && !IsTop(path) && Path.GetDirectoryName(path) is { } parent) Show(parent);
    }

    /// <summary>A row is rebuilt when its count changes, so it's marked as the open one again.</summary>
    private void FolderButtonLoaded(object sender, RoutedEventArgs e)
    {
        if (sender is RadioButton { DataContext: FolderRow row } button && IsInside(row))
            button.IsChecked = true;
    }

    private bool IsInside(FolderRow row) => _open is { } open && (open + "\\").StartsWith(row.Path + "\\", StringComparison.OrdinalIgnoreCase);

    private void FitPhotos(object sender, SizeChangedEventArgs e)
    {
        if (e.NewSize.Width < 1) return;
        var columns = Math.Max(2, (int)Math.Round(e.NewSize.Width / 245));
        TileSize = Math.Floor((e.NewSize.Width + 3) / columns);
        _contents.SetColumns(columns);
    }

    private void OpenTile(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { DataContext: Tile tile }) return;
        if (tile.IsFolder) Show(tile.Path); else OpenInWindows(tile.Path);
    }

    private void OpenMain(object sender, RoutedEventArgs e) => OpenInWindows(_settings.MainFolder);
    private void OpenCurrent(object sender, RoutedEventArgs e) { if (_open is { } path) OpenInWindows(path); }

    private static void OpenInWindows(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return;
        try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }); }
        catch (Win32Exception) { } // No program for this kind of file, and Windows has said so.
    }

    private async void ChooseFolder(object sender, RoutedEventArgs e)
    {
        var d = new OpenFolderDialog { Title = "Choose the main folder" };
        if (Directory.Exists(_settings.MainFolder)) d.InitialDirectory = _settings.MainFolder;
        if (d.ShowDialog(this) != true) return;
        _settings.MainFolder = d.FolderName;
        GoHome(sender, e);
        await StartReceiverAsync();
    }

    // Panels

    private void ShowPanel(FrameworkElement panel)
    {
        foreach (var one in new FrameworkElement[] { Question, Blocked, NewFolder, Settings }) one.Visibility = one == panel ? Visibility.Visible : Visibility.Collapsed;
        Veil.Visibility = Visibility.Visible;
    }

    private void ClosePanel(object sender, RoutedEventArgs e) => Veil.Visibility = Visibility.Collapsed;
    private void ShowSettings(object sender, RoutedEventArgs e) => ShowPanel(Settings);

    private void AskNewFolder(object sender, RoutedEventArgs e)
    {
        NewFolderName.Text = "";
        NewFolderNote.Text = "It shows up on your iPhone too.";
        ShowPanel(NewFolder);
        NewFolderName.Focus();
    }

    private void CreateFolder(object sender, RoutedEventArgs e)
    {
        if (_server is null || NewFolder.Visibility != Visibility.Visible || string.IsNullOrWhiteSpace(NewFolderName.Text)) return;
        try
        {
            _server.Store.CreateFolder("", NewFolderName.Text);
            ClosePanel(sender, e);
            ReadFolders();
        }
        catch (Exception x) when (x is ReceiverException or IOException or UnauthorizedAccessException) { NewFolderNote.Text = x.Message; }
    }

    private void ShowQuestion(PairRequest? request)
    {
        if (request == _asking) return;
        _asking = request;
        if (request is null) { Veil.Visibility = Visibility.Collapsed; return; }
        ShowPanel(Question);
        QuestionTitle.Text = $"Allow \u201C{request.Name}\u201D?";
        QuestionCode.Text = string.Join('\u2002', request.Code.ToCharArray());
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

    // The window itself

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, in int value, int size);

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var source = (HwndSource)PresentationSource.FromVisual(this)!;
        source.CompositionTarget.BackgroundColor = Colors.Transparent;
        const int darkMode = 20, backdrop = 38, acrylic = 3;
        _ = DwmSetWindowAttribute(source.Handle, darkMode, 1, sizeof(int));
        // Frosted glass behind the sidebar. Windows versions without it get a plain dark one.
        if (DwmSetWindowAttribute(source.Handle, backdrop, acrylic, sizeof(int)) != 0) Sidebar.Background = new SolidColorBrush(Color.FromRgb(0x24, 0x24, 0x27));
    }

    private void FitScreen(object? sender, EventArgs e)
    {
        // A maximised window reaches slightly past the screen's edges.
        Everything.Margin = new Thickness(WindowState == WindowState.Maximized ? 7 : 0);
        MaximiseButton.Content = WindowState == WindowState.Maximized ? "\uE923" : "\uE922";
    }

    private void Minimise(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void Maximise(object sender, RoutedEventArgs e) => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
    private void CloseWindow(object sender, RoutedEventArgs e) => Close();

    protected override void OnClosing(CancelEventArgs e)
    {
        e.Cancel = true;
        Hide();
        if (_toldAboutTray) return;
        _toldAboutTray = true;
        HiddenToTray?.Invoke();
    }
}
