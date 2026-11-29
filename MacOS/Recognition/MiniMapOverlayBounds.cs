using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>在原版 HUD 位置附近寻找小地图圆边，使用同一范围截取地形和绘制点位。</summary>
internal static class MiniMapOverlayBounds
{
    /// <summary>只接受多个方向均有圆周证据的候选，圆边不清楚时沿用原版范围。</summary>
    public static Rect Locate(Mat frame, Rect expected)
    {
        var margin = (int)Math.Ceiling(expected.Width * 0.28);
        var bounds = new Rect(0, 0, frame.Width, frame.Height);
        var search = new Rect(expected.X - margin, expected.Y - margin,
            expected.Width + 2 * margin, expected.Height + 2 * margin) & bounds;
        if (expected.Width < 40)
            return expected;

        using var hud = new Mat(frame, search);
        using var smooth = new Mat();
        Cv2.GaussianBlur(hud, smooth, new Size(5, 5), 1.1);
        var circles = Cv2.HoughCircles(smooth, HoughModes.Gradient, dp: 1, minDist: expected.Width / 12d,
            param1: 85, param2: 26,
            minRadius: (int)Math.Round(expected.Width * 0.37), maxRadius: (int)Math.Round(expected.Width * 0.58));
        if (circles.Length == 0)
            return expected;

        using var gradX = smooth.Sobel(MatType.CV_32F, 1, 0);
        using var gradY = smooth.Sobel(MatType.CV_32F, 0, 1);
        var idealX = expected.X + (expected.Width - 1) / 2d;
        var idealY = expected.Y + (expected.Height - 1) / 2d;
        var best = expected;
        var bestScore = double.NegativeInfinity;
        foreach (var circle in circles)
        {
            var x = search.X + circle.Center.X;
            var y = search.Y + circle.Center.Y;
            var distance = double.Hypot(x - idealX, y - idealY);
            if (distance > expected.Width * 0.19)
                continue;

            var side = (int)Math.Round(circle.Radius * 2);
            var radius = (side - 1) / 2d;
            var area = new Rect((int)Math.Round(x - radius), (int)Math.Round(y - radius), side, side);
            if ((area & bounds) != area)
                continue;

            var supported = CountRadialEdges(gradX, gradY, circle);
            if (supported < 31)
                continue;
            var score = supported - 0.12 * distance - 0.08 * Math.Abs(side - expected.Width);
            if (score > bestScore)
            {
                bestScore = score;
                best = area;
            }
        }
        return best;
    }

    /// <summary>圆周的四个象限都应有足够的径向梯度，排除地形里单个弧段或 HUD 按钮。</summary>
    private static int CountRadialEdges(Mat gradX, Mat gradY, CircleSegment circle)
    {
        const int samplesPerQuadrant = 12;
        var total = 0;
        for (var quadrant = 0; quadrant < 4; quadrant++)
        {
            var supported = 0;
            for (var i = 0; i < samplesPerQuadrant; i++)
            {
                var angle = (quadrant * samplesPerQuadrant + i) * Math.Tau / (4 * samplesPerQuadrant);
                var dx = Math.Cos(angle);
                var dy = Math.Sin(angle);
                for (var offset = -2; offset <= 2; offset++)
                {
                    var x = (int)Math.Round(circle.Center.X + (circle.Radius + offset) * dx);
                    var y = (int)Math.Round(circle.Center.Y + (circle.Radius + offset) * dy);
                    if ((uint)x >= (uint)gradX.Width || (uint)y >= (uint)gradX.Height)
                        continue;
                    var gx = gradX.At<float>(y, x);
                    var gy = gradY.At<float>(y, x);
                    var radial = Math.Abs(gx * dx + gy * dy);
                    if (radial >= 36 && radial * radial >= 0.72 * (gx * gx + gy * gy))
                    {
                        supported++;
                        break;
                    }
                }
            }
            if (supported < 5)
                return 0;
            total += supported;
        }
        return total;
    }
}
