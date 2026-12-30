using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace Scena.Windows.Views;

/// <summary>
/// Lightweight variable-width wrapping panel for rounded genre, source-tag, and cast chips
/// in the Library detail inspector (zero extra NuGet dependencies).
/// </summary>
public sealed class WrapPanel : Panel
{
    public static readonly DependencyProperty HorizontalSpacingProperty = DependencyProperty.Register(
        nameof(HorizontalSpacing),
        typeof(double),
        typeof(WrapPanel),
        new PropertyMetadata(6.0, OnSpacingChanged));

    public static readonly DependencyProperty VerticalSpacingProperty = DependencyProperty.Register(
        nameof(VerticalSpacing),
        typeof(double),
        typeof(WrapPanel),
        new PropertyMetadata(6.0, OnSpacingChanged));

    public double HorizontalSpacing
    {
        get => (double)GetValue(HorizontalSpacingProperty);
        set => SetValue(HorizontalSpacingProperty, value);
    }

    public double VerticalSpacing
    {
        get => (double)GetValue(VerticalSpacingProperty);
        set => SetValue(VerticalSpacingProperty, value);
    }

    private static void OnSpacingChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is WrapPanel panel)
        {
            panel.InvalidateMeasure();
        }
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        double maxWidth = double.IsInfinity(availableSize.Width) ? double.MaxValue : availableSize.Width;
        double hSpace = Math.Max(0, HorizontalSpacing);
        double vSpace = Math.Max(0, VerticalSpacing);

        double lineWidth = 0;
        double lineHeight = 0;
        double totalHeight = 0;
        double widestLine = 0;

        foreach (UIElement child in Children)
        {
            if (child.Visibility == Visibility.Collapsed)
            {
                continue;
            }
            child.Measure(new Size(maxWidth, double.PositiveInfinity));
            var desired = child.DesiredSize;
            double itemWidth = desired.Width;

            if (lineWidth > 0 && lineWidth + hSpace + itemWidth > maxWidth)
            {
                widestLine = Math.Max(widestLine, lineWidth);
                totalHeight += lineHeight + vSpace;
                lineWidth = itemWidth;
                lineHeight = desired.Height;
            }
            else
            {
                lineWidth = lineWidth > 0 ? lineWidth + hSpace + itemWidth : itemWidth;
                lineHeight = Math.Max(lineHeight, desired.Height);
            }
        }

        widestLine = Math.Max(widestLine, lineWidth);
        totalHeight += lineHeight;
        return new Size(widestLine, totalHeight);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        double maxWidth = Math.Max(0, finalSize.Width);
        double hSpace = Math.Max(0, HorizontalSpacing);
        double vSpace = Math.Max(0, VerticalSpacing);

        double x = 0;
        double y = 0;
        double lineHeight = 0;

        foreach (UIElement child in Children)
        {
            if (child.Visibility == Visibility.Collapsed)
            {
                continue;
            }
            var desired = child.DesiredSize;
            if (x > 0 && x + desired.Width > maxWidth)
            {
                x = 0;
                y += lineHeight + vSpace;
                lineHeight = 0;
            }
            child.Arrange(new Rect(x, y, Math.Min(desired.Width, Math.Max(0, maxWidth - x)), desired.Height));
            x += desired.Width + hSpace;
            lineHeight = Math.Max(lineHeight, desired.Height);
        }

        return finalSize;
    }
}
