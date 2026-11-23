using System.Text.Json;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using OpenCvSharp;

namespace BetterGI.Mac.Recognition;

/// <summary>使用原版分层地图的色彩图粗定位，再用灰度图精定位。</summary>
internal sealed class MapTemplateMatcher : IDisposable
{
    private const int RoughSize = 52;
    private const int ExactSize = 260;
    private const double MinimumConfidence = 0.95;
    private readonly Layer[] _layers;
    private Layer? _cachedLayer;
    private Mat? _cachedExact;
    private Mat? _cachedColor;

    /// <summary>仅索引清单，匹配时按需解码对应图层，控制大地图的内存占用。</summary>
    public MapTemplateMatcher(string directory)
    {
        _layers = Directory.EnumerateFiles(directory, "*.json")
            .SelectMany(path => JsonSerializer.Deserialize<Layer[]>(File.ReadAllBytes(path)) ?? [])
            .Where(layer => layer.Scale > 0 && Path.GetFileName(layer.LayerId) == layer.LayerId)
            .OrderBy(layer => layer.Floor != 0)
            .ThenBy(layer => !layer.LayerId.StartsWith("MapBack", StringComparison.OrdinalIgnoreCase))
            .ToArray();
        foreach (var layer in _layers)
            layer.Directory = directory;
    }

    /// <summary>按上一帧的位置筛选图层。只有全局定位才搜索整张图。</summary>
    public Point2f? Match(Mat template, Mat mask, Point2f? hint)
    {
        if (_layers.Length == 0 || Cv2.CountNonZero(mask) < 512)
            return null;

        using var rough = Resize(template, RoughSize, InterpolationFlags.Area);
        using var roughMask = Resize(mask, RoughSize, InterpolationFlags.Nearest);
        using var templateGray = new Mat();
        Cv2.CvtColor(template, templateGray, ColorConversionCodes.BGR2GRAY);
        using var exact = Resize(templateGray, ExactSize, InterpolationFlags.Cubic);
        using var exactMask = Resize(mask, ExactSize, InterpolationFlags.Nearest);
        var roughQuality = new TemplateMatchNormalizer(rough, roughMask);
        var exactQuality = new TemplateMatchNormalizer(exact, exactMask);
        var candidates = _layers.Where(layer => hint is null || (layer.Left - hint.Value.X >= -200 && layer.Top - hint.Value.Y >= -200));
        foreach (var layer in candidates.OrderBy(layer => layer != _cachedLayer))
        {
            using var decoded = layer == _cachedLayer && _cachedColor is not null
                ? null : Cv2.ImRead(layer.ColorPath, ImreadModes.Color);
            var color = decoded ?? _cachedColor!;
            if (color.Empty())
                continue;
            var roughRegion = hint is { } center
                ? SearchRect(layer.ImagePoint(center, 5), (int)(50 * layer.Scale), RoughSize) & Bounds(color)
                : Bounds(color);
            if (roughRegion.Width < RoughSize || roughRegion.Height < RoughSize)
                continue;

            using var search = new Mat(color, roughRegion);
            var (candidate, difference) = TemplateMatchHelper.MatchTemplate(search, rough, TemplateMatchModes.SqDiff, roughMask);
            roughQuality.Reset();
            if (!double.IsFinite(difference) || !roughQuality.Update(Math.Max(0, difference)) || roughQuality.Confidence() < MinimumConfidence)
                continue;

            var seed = layer.GamePoint(roughRegion.X + candidate.X + RoughSize / 2f, roughRegion.Y + candidate.Y + RoughSize / 2f, 5);
            var gray = LoadExact(layer, color);
            var region = SearchRect(layer.ImagePoint(seed, 1), 20, ExactSize) & Bounds(gray);
            if (region.Width < ExactSize || region.Height < ExactSize)
                continue;
            using var exactSearch = new Mat(gray, region);
            var (position, error) = TemplateMatchHelper.MatchTemplateSubPix(exactSearch, exact, TemplateMatchModes.SqDiff, exactMask);
            exactQuality.Reset();
            if (double.IsFinite(error) && exactQuality.Update(Math.Max(0, error)) && exactQuality.Confidence() >= MinimumConfidence)
                return layer.GamePoint(region.X + position.X + ExactSize / 2f, region.Y + position.Y + ExactSize / 2f, 1);
        }
        return null;
    }

    /// <summary>保留当前分层的灰度图供后续帧复用，及时释放上一张图。</summary>
    private Mat LoadExact(Layer layer, Mat color)
    {
        if (_cachedLayer == layer && _cachedExact is not null)
            return _cachedExact;
        _cachedExact?.Dispose();
        _cachedColor?.Dispose();
        _cachedLayer = layer;
        _cachedExact = Cv2.ImRead(layer.GrayPath, ImreadModes.Grayscale);
        _cachedColor = color.Clone();
        return _cachedExact;
    }

    /// <summary>生成与原版采样尺寸一致的模板副本。</summary>
    private static Mat Resize(Mat source, int side, InterpolationFlags interpolation)
    {
        var result = new Mat();
        Cv2.Resize(source, result, new Size(side, side), interpolation: interpolation);
        return result;
    }

    /// <summary>在预测中心外扩搜索窗口，并为整张匹配模板预留尺寸。</summary>
    private static Rect SearchRect(Point center, int radius, int side)
        => new(center.X - radius - side / 2, center.Y - radius - side / 2, radius * 2 + side, radius * 2 + side);

    /// <summary>返回 OpenCV 图像的有效像素范围。</summary>
    private static Rect Bounds(Mat image) => new(0, 0, image.Width, image.Height);

    public void Dispose()
    {
        _cachedExact?.Dispose();
        _cachedColor?.Dispose();
    }

    /// <summary>原版地图清单所定义的坐标变换和资源名称。</summary>
    private sealed class Layer
    {
        public string Directory { get; set; } = "";
        public string LayerId { get; set; } = "";
        public double Scale { get; set; } = 1;
        public double Left { get; set; }
        public double Top { get; set; }
        public int Floor { get; set; }
        public bool IsOverSize { get; set; }

        public string ColorPath => Path.Combine(Directory, LayerId + "_color.webp");
        public string GrayPath => Path.Combine(Directory, LayerId + (IsOverSize ? "_gray.png" : "_gray.webp"));

        public Point ImagePoint(Point2f position, double zoom)
            => new((int)Math.Round((Left - position.X) * Scale / zoom), (int)Math.Round((Top - position.Y) * Scale / zoom));

        public Point2f GamePoint(float x, float y, double zoom)
            => new((float)(Left - x * zoom / Scale), (float)(Top - y * zoom / Scale));
    }
}
