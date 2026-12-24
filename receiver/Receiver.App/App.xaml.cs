using System.Windows;
using Forms = System.Windows.Forms;

namespace Receiver.App;

public partial class App : Application
{
    private Mutex? _single;
    private EventWaitHandle? _show;
    private Forms.NotifyIcon? _tray;
    private MainWindow? _window;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (e.Args is [Firewall.Argument, var port])
        {
            Shutdown(int.TryParse(port, out var number) ? Firewall.Allow(number) : 1);
            return;
        }
        _show = new EventWaitHandle(false, EventResetMode.AutoReset, "PCUploadReceiver.Show");
        _single = new Mutex(true, "PCUploadReceiver.Single", out var first);
        if (!first)
        {
            _show.Set(); // Already running: bring that window forward instead.
            Shutdown();
            return;
        }

        _window = new MainWindow();
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("Open", null, (_, _) => ShowWindow());
        menu.Items.Add("Quit", null, async (_, _) => await QuitAsync());
        using var icon = GetResourceStream(new Uri("pack://application:,,,/app.ico")).Stream;
        _tray = new Forms.NotifyIcon
        {
            Icon = new System.Drawing.Icon(icon), Text = "PC Upload Receiver", Visible = true, ContextMenuStrip = menu
        };
        _tray.MouseClick += (_, a) => { if (a.Button == Forms.MouseButtons.Left) ShowWindow(); };
        _window.NeedsAttention += ShowWindow;
        _window.HiddenToTray += () => _tray.ShowBalloonTip(3000, "Still receiving",
            "The receiver keeps running here. Right-click the icon to quit.", Forms.ToolTipIcon.None);

        new Thread(() => { while (_show.WaitOne()) Dispatcher.BeginInvoke(ShowWindow); }) { IsBackground = true }.Start();

        if (!e.Args.Contains("--hidden") || _window.NeedsFolder) ShowWindow();
        _ = _window.StartReceiverAsync();
    }

    private void ShowWindow()
    {
        if (_window is null) return;
        _window.Show();
        if (_window.WindowState == WindowState.Minimized) _window.WindowState = WindowState.Normal;
        _window.Activate();
    }

    private async Task QuitAsync()
    {
        _tray?.Dispose();
        if (_window is not null) await _window.StopReceiverAsync();
        Shutdown();
    }
}
