using System.Diagnostics;
using System.Numerics;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Media3D;
using System.Windows.Threading;

namespace Receiver.App;

public enum ChromeShape { Ready, Receiving, Joining }

/// <summary>Chrome.fx and the numbers it needs. The graphics card draws it at the screen's full sharpness.</summary>
public sealed class ChromeEffect : ShaderEffect
{
    private static readonly PixelShader Shader = new() { UriSource = new Uri("pack://application:,,,/Chrome.ps") };
    private static readonly DependencyProperty[] Registers = [.. Enumerable.Range(0, 18).Select(i =>
        DependencyProperty.Register("C" + i, typeof(Point4D), typeof(ChromeEffect), new UIPropertyMetadata(new Point4D(), PixelShaderConstantCallback(i))))];

    public ChromeEffect()
    {
        PixelShader = Shader;
        foreach (var register in Registers) UpdateShaderValue(register);
    }

    public void Set(int register, double x, double y = 0, double z = 0, double w = 0) => SetValue(Registers[register], new Point4D(x, y, z, w));
}

/// <summary>The living metal, the same shapes and movement as in the iPhone app. It only moves while it can be seen.</summary>
public sealed class LiveChrome : FrameworkElement
{
    private readonly ChromeEffect _effect = new();
    private readonly DispatcherTimer _timer = new(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(33) };
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private readonly Vector3[] _stops = [.. Enumerable.Repeat(new Vector3(0.5f), 8)];
    private Vector3[]? _colours;
    private double _last, _phase, _pace = 0.8, _tint, _drop = 1;
    private int _waiting;
    private ChromeShape _shape;

    public LiveChrome()
    {
        IsHitTestVisible = false;
        Effect = _effect;
        _timer.Tick += (_, _) => Step();
        IsVisibleChanged += (_, _) => Run();
        Loaded += (_, _) =>
        {
            if (Window.GetWindow(this) is { } window) window.StateChanged += (_, _) => Run();
            Run();
        };
    }

    public ChromeShape Shape
    {
        get => _shape;
        set { _shape = value; if (value != ChromeShape.Receiving) { _drop = 1; _waiting = 0; } }
    }
    public bool Busy { get; set; }

    /// <summary>A photo arrived: it falls in as a drop. At most two wait their turn.</summary>
    public void AddDrop() => _waiting = Math.Min(2, _waiting + 1);

    /// <summary>The metal takes on these colours, or goes back to silver.</summary>
    public void SetColours(Vector3[]? stops) => _colours = stops;

    // The effect needs something to be drawn on.
    protected override void OnRender(DrawingContext context) => context.DrawRectangle(Brushes.Black, null, new Rect(RenderSize));

    private void Run()
    {
        var show = IsVisible && Window.GetWindow(this)?.WindowState != WindowState.Minimized;
        if (show == _timer.IsEnabled) return;
        _last = _clock.Elapsed.TotalSeconds;
        if (show) { Step(); _timer.Start(); } else _timer.Stop();
    }

    private void Step()
    {
        var now = _clock.Elapsed.TotalSeconds;
        var dt = Math.Min(now - _last, 0.1);
        _last = now;
        var calm = !SystemParameters.ClientAreaAnimation;
        _pace += ((calm ? 0.08 : Busy ? 1.7 : 0.8) - _pace) * Math.Min(1, dt * 2);
        _phase += dt * _pace;
        _tint += ((_colours is null ? 0 : 1) - _tint) * Math.Min(1, dt * 1.5);
        if (_colours is { } target)
        {
            var share = _tint < 0.05 ? 1 : (float)Math.Min(1, dt * 1.5);
            for (var i = 0; i < 8; i++) _stops[i] = Vector3.Lerp(_stops[i], target[i], share);
        }
        if (_drop < 1) _drop = Math.Min(1, _drop + dt / 1.1);
        if (_drop >= 1 && _waiting > 0 && !calm) { _waiting--; _drop = 0; }
        if (ActualWidth <= 0 || ActualHeight <= 0) return;

        var wide = _shape switch { ChromeShape.Receiving => 0.95, ChromeShape.Joining => 1.45, _ => 1.30 };
        var unit = 1.14 / Math.Min(ActualWidth, ActualHeight * wide);
        double t = _phase, ripple;
        switch (_shape)
        {
            case ChromeShape.Receiving:
                ripple = 0.05;
                var gulp = Smooth(0.75, 0.9, _drop) * (1 - Smooth(0.9, 1, _drop));
                Ball(0, 0, -0.30, 0, 0.66, 1.2 + 0.05 * gulp, 0.92 - 0.04 * gulp, 0.35);
                Ball(1, 0.10 + 0.04 * Math.Sin(t * 0.7), 0.42 + 0.05 * Math.Sin(t * 0.9), 0.05, 0.17, 1, 1.1, 0.24);
                if (_drop < 1) Ball(2, -0.22 + 0.2 * _drop, 1.35 - _drop * _drop, 0, 0.11, 1, 1.12, 0.2); else Hide(2);
                break;
            case ChromeShape.Joining:
                ripple = 0.045;
                var apart = 0.60 + 0.05 * Math.Sin(t * 0.6);
                Ball(0, -apart, 0.03 * Math.Sin(t * 0.8), 0, 0.42, 1, 1, 0.32);
                Ball(1, apart, 0.03 * Math.Sin(t * 0.8 + 2), 0, 0.42, 1, 1, 0.32);
                Ball(2, 0, 0, 0, 0.12 + 0.02 * Math.Sin(t * 0.6), 3, 0.8, 0.32);
                break;
            default:
                ripple = 0.07;
                Ball(0, 0, 0, 0, 0.60, 1.25, 0.86, 0.35);
                Ball(1, 0.42 + 0.08 * Math.Sin(t * 0.5), 0.18 + 0.07 * Math.Cos(t * 0.6), 0.1, 0.35, 1, 1, 0.35);
                Ball(2, -0.48 + 0.06 * Math.Cos(t * 0.45), -0.12 + 0.08 * Math.Sin(t * 0.55), 0, 0.37, 1, 0.9, 0.35);
                break;
        }
        Hide(3);
        _effect.Set(0, ActualWidth * unit, ActualHeight * unit, t, ripple);
        _effect.Set(1, _tint);
        for (var i = 0; i < 8; i++) _effect.Set(10 + i, _stops[i].X, _stops[i].Y, _stops[i].Z, 1);
    }

    private void Ball(int i, double x, double y, double z, double radius, double stretchX, double stretchY, double softness)
    {
        _effect.Set(2 + i, x, y, z, radius);
        _effect.Set(6 + i, 1 / stretchX, 1 / stretchY, 1 / softness, Math.Min(Math.Min(stretchX, stretchY), 1));
    }

    private void Hide(int i) => Ball(i, 0, 90, 0, 0.1, 1, 1, 0.2);

    private static double Smooth(double from, double to, double v)
    {
        var s = Math.Clamp((v - from) / (to - from), 0, 1);
        return s * s * (3 - 2 * s);
    }
}
