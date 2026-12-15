// The screen takeover: an animated layer that lets clicks through, and a small card with
// Dismiss and Snooze. Neither window takes focus, so a ringing alarm cannot swallow what you
// are typing. Built in code, like UsagePopup, so there is no markup to get wrong.
//
// Ported from AlarmFlash in apps/macos/Sources/Alarms.swift.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using Bitling.Native;
using Brush = System.Windows.Media.Brush;
using Button = System.Windows.Controls.Button;
using Brushes = System.Windows.Media.Brushes;
using Color = System.Windows.Media.Color;
using FontFamily = System.Windows.Media.FontFamily;
using HorizontalAlignment = System.Windows.HorizontalAlignment;
using Orientation = System.Windows.Controls.Orientation;
using Rectangle = System.Windows.Shapes.Rectangle;

namespace Bitling.Alarms;

sealed class AlarmFlash
{
    public const int SnoozeMinutes = 5;
    private static readonly Color Accent = Color.FromRgb(0x7e, 0xe7, 0xd7);
    private static readonly FontFamily Font = new("Segoe UI");
    private static readonly string[] Looks = { "glow", "confetti", "ripple", "banner" };

    private readonly Random _random = new();
    private Window? _effect;
    private Window? _card;
    private DispatcherTimer? _chime;
    private DispatcherTimer? _giveUp;
    private Action? _onSnooze;

    private static bool ReduceMotion => !SystemParameters.ClientAreaAnimation;

    /// `dpiScale` is the display scaling of the pet window, used to turn pixels into WPF units.
    public void Show(string title, string time, string style, string icon, double dpiScale, Action onSnooze)
    {
        Close();
        _onSnooze = onSnooze;
        var screen = System.Windows.Forms.Screen.FromPoint(System.Windows.Forms.Cursor.Position).Bounds;
        var area = new Rect(screen.X / dpiScale, screen.Y / dpiScale, screen.Width / dpiScale, screen.Height / dpiScale);
        var look = style == "surprise" ? Looks[_random.Next(Looks.Length)] : style;

        _effect = MakeEffect(look, title, icon, area);
        _card = MakeCard(icon.Length == 0 ? title : $"{icon} {title}", time, area);
        _effect.Show();
        WindowInterop.SetClickThrough(_effect, true);
        _card.Show();
        _card.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(300)));

        Ring();
        _chime = new DispatcherTimer { Interval = TimeSpan.FromSeconds(12) };
        _chime.Tick += (_, _) => Ring();
        _chime.Start();
        _giveUp = new DispatcherTimer { Interval = TimeSpan.FromMinutes(3) };
        _giveUp.Tick += (_, _) => Close();
        _giveUp.Start();
    }

    public void Close()
    {
        _chime?.Stop(); _chime = null;
        _giveUp?.Stop(); _giveUp = null;
        _effect?.Close(); _effect = null;
        _card?.Close(); _card = null;
        _onSnooze = null;
    }

    private static void Ring() => System.Media.SystemSounds.Exclamation.Play();

    private static Window OverlayWindow(Rect area) => new()
    {
        WindowStyle = WindowStyle.None,
        ResizeMode = ResizeMode.NoResize,
        AllowsTransparency = true,
        Background = Brushes.Transparent,
        ShowInTaskbar = false,
        ShowActivated = false,
        Topmost = true,
        Focusable = false,
        WindowStartupLocation = WindowStartupLocation.Manual,
        Left = area.Left, Top = area.Top, Width = area.Width, Height = area.Height,
    };

    // MARK: effects

    private Window MakeEffect(string look, string title, string icon, Rect area)
    {
        var window = OverlayWindow(area);
        window.Content = look switch
        {
            "confetti" when !ReduceMotion => Confetti(area, icon),
            "ripple" => Ripples(area),
            "banner" => Banner(area, icon.Length == 0 ? title : $"{icon}  {title}  {icon}"),
            _ => Glow(area),
        };
        return window;
    }

    private static UIElement Glow(Rect area)
    {
        var brush = new RadialGradientBrush { GradientOrigin = new Point(0.5, 0.5), Center = new Point(0.5, 0.5), RadiusX = 0.75, RadiusY = 0.75 };
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(0, Accent.R, Accent.G, Accent.B), 0.0));
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(0, Accent.R, Accent.G, Accent.B), 0.62));
        brush.GradientStops.Add(new GradientStop(Color.FromArgb(150, Accent.R, Accent.G, Accent.B), 1.0));
        var layer = new Rectangle { Width = area.Width, Height = area.Height, Fill = brush, IsHitTestVisible = false };
        if (!ReduceMotion)
            layer.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.35, 1, TimeSpan.FromMilliseconds(900))
            { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever, EasingFunction = new SineEase() });
        return layer;
    }

    /// Paper confetti in the pet's palette falls from the top edge; the alarm's emoji tumbles down with it.
    private UIElement Confetti(Rect area, string icon)
    {
        var canvas = new Canvas { Width = area.Width, Height = area.Height, IsHitTestVisible = false, ClipToBounds = true };
        Color[] palette =
        {
            Accent, Color.FromRgb(0xff, 0xc7, 0x5c), Color.FromRgb(0xff, 0x7a, 0x7a),
            Color.FromRgb(0x9e, 0x94, 0xff), Color.FromRgb(0x5f, 0xd4, 0x93),
        };
        for (var i = 0; i < 70; i++)
        {
            FrameworkElement piece = icon.Length > 0 && i % 7 == 0
                ? new TextBlock { Text = icon, FontSize = 30 + _random.Next(14) }
                : new Rectangle
                {
                    Width = 10 + _random.Next(6), Height = 6 + _random.Next(4), RadiusX = 2, RadiusY = 2,
                    Fill = new SolidColorBrush(palette[_random.Next(palette.Length)]),
                };
            var spin = new RotateTransform(_random.Next(360));
            piece.RenderTransform = spin;
            piece.RenderTransformOrigin = new Point(0.5, 0.5);
            Canvas.SetLeft(piece, _random.NextDouble() * area.Width);
            Canvas.SetTop(piece, -60);
            canvas.Children.Add(piece);

            var begin = TimeSpan.FromSeconds(_random.NextDouble() * 7);
            var fall = TimeSpan.FromSeconds(5 + _random.NextDouble() * 4);
            piece.BeginAnimation(Canvas.TopProperty, new DoubleAnimation(-60, area.Height + 60, fall)
            { BeginTime = begin, RepeatBehavior = RepeatBehavior.Forever });
            spin.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(spin.Angle, spin.Angle + (_random.Next(2) == 0 ? 540 : -540), fall)
            { BeginTime = begin, RepeatBehavior = RepeatBehavior.Forever });
        }
        return canvas;
    }

    /// Rings leave the card and sweep out to the screen edges, one after another.
    private static UIElement Ripples(Rect area)
    {
        var canvas = new Canvas { Width = area.Width, Height = area.Height, IsHitTestVisible = false };
        const double diameter = 220;
        var count = ReduceMotion ? 1 : 4;
        for (var i = 0; i < count; i++)
        {
            var scale = new ScaleTransform(0.5, 0.5);
            var ring = new Ellipse
            {
                Width = diameter, Height = diameter, StrokeThickness = 4,
                Stroke = new SolidColorBrush(Accent), Opacity = ReduceMotion ? 0.7 : 0,
                RenderTransform = scale, RenderTransformOrigin = new Point(0.5, 0.5),
            };
            Canvas.SetLeft(ring, area.Width / 2 - diameter / 2);
            Canvas.SetTop(ring, area.Height / 2 - diameter / 2 - 60);
            canvas.Children.Add(ring);
            if (ReduceMotion) continue;

            var duration = TimeSpan.FromSeconds(3.2);
            var begin = TimeSpan.FromSeconds(i * 0.8);
            var grow = new DoubleAnimation(0.5, Math.Max(area.Width, area.Height) / diameter * 1.6, duration)
            { BeginTime = begin, RepeatBehavior = RepeatBehavior.Forever, EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } };
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, grow);
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, grow);
            var fade = new DoubleAnimationUsingKeyFrames { BeginTime = begin, Duration = duration, RepeatBehavior = RepeatBehavior.Forever };
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0.9, KeyTime.FromPercent(0)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0.5, KeyTime.FromPercent(0.5)));
            fade.KeyFrames.Add(new LinearDoubleKeyFrame(0, KeyTime.FromPercent(1)));
            ring.BeginAnimation(UIElement.OpacityProperty, fade);
        }
        return canvas;
    }

    /// The message in giant type, sweeping across a dark band like a station departure board.
    private static UIElement Banner(Rect area, string text)
    {
        const double height = 190;
        var label = new TextBlock
        {
            Text = text.ToUpperInvariant(), FontFamily = Font, FontSize = 110, FontWeight = FontWeights.ExtraBold,
            Foreground = new SolidColorBrush(Accent), VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Left, TextWrapping = TextWrapping.NoWrap,
        };
        label.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var textWidth = label.DesiredSize.Width + 120;
        var move = new TranslateTransform(ReduceMotion ? Math.Max(40, (area.Width - textWidth) / 2) : area.Width, 0);
        label.RenderTransform = move;
        if (!ReduceMotion)
            move.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(area.Width, -textWidth, TimeSpan.FromSeconds((area.Width + textWidth) / 260))
            { RepeatBehavior = RepeatBehavior.Forever });

        var band = new Border
        {
            Height = height, VerticalAlignment = VerticalAlignment.Top, ClipToBounds = true,
            Margin = new Thickness(0, area.Height * 0.32 - height / 2, 0, 0),
            Background = new SolidColorBrush(Color.FromArgb(210, 13, 14, 18)),
            BorderBrush = new SolidColorBrush(Accent), BorderThickness = new Thickness(0, 3, 0, 3),
            Child = label, IsHitTestVisible = false,
        };
        return new Grid { Width = area.Width, Height = area.Height, Children = { band }, IsHitTestVisible = false };
    }

    // MARK: card

    private Window MakeCard(string title, string time, Rect area)
    {
        const double width = 460, height = 210;
        var window = new Window
        {
            WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, AllowsTransparency = true,
            Background = Brushes.Transparent, ShowInTaskbar = false, ShowActivated = false, Topmost = true,
            WindowStartupLocation = WindowStartupLocation.Manual, Width = width, Height = height,
            Left = area.Left + (area.Width - width) / 2, Top = area.Top + (area.Height - height) / 2 - 60,
        };

        var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(28, 0, 28, 0) };
        stack.Children.Add(new TextBlock
        {
            Text = title, FontFamily = Font, FontSize = 28, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White,
            TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxHeight = 80, TextTrimming = TextTrimming.CharacterEllipsis,
        });
        stack.Children.Add(new TextBlock
        {
            Text = time, FontFamily = new FontFamily("Consolas"), FontSize = 13, Margin = new Thickness(0, 8, 0, 20),
            Foreground = new SolidColorBrush(Color.FromArgb(150, 255, 255, 255)), TextAlignment = TextAlignment.Center,
        });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
        buttons.Children.Add(CardButton($"Snooze {SnoozeMinutes} min", primary: false, () =>
        {
            var action = _onSnooze;
            Close();
            action?.Invoke();
        }));
        buttons.Children.Add(CardButton("Dismiss", primary: true, Close));
        stack.Children.Add(buttons);

        window.Content = new Border
        {
            CornerRadius = new CornerRadius(22), Background = new SolidColorBrush(Color.FromArgb(235, 22, 24, 32)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(115, Accent.R, Accent.G, Accent.B)), BorderThickness = new Thickness(1),
            Child = stack,
        };
        return window;
    }

    private static Button CardButton(string text, bool primary, Action onClick)
    {
        var button = new Button
        {
            Content = text, Width = 160, Height = 34, Margin = new Thickness(6, 0, 6, 0), Focusable = false,
            FontFamily = Font, FontSize = 13, FontWeight = FontWeights.Medium, Cursor = System.Windows.Input.Cursors.Hand,
            Foreground = primary ? new SolidColorBrush(Color.FromRgb(13, 14, 18)) : Brushes.White,
            Background = primary ? new SolidColorBrush(Accent) : new SolidColorBrush(Color.FromArgb(31, 255, 255, 255)),
            BorderThickness = new Thickness(0),
            Template = RoundedButtonTemplate(),
        };
        button.Click += (_, _) => onClick();
        return button;
    }

    /// A plain rounded button, so the default Windows hover chrome does not repaint it grey.
    private static ControlTemplate RoundedButtonTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(10));
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var content = new FrameworkElementFactory(typeof(ContentPresenter));
        content.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        content.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(content);
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }
}
