using System.Globalization;
using System.Text.RegularExpressions;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>用原版队伍编号、出战标识、头像模型和战技冷却区域识别单人四角色队伍。</summary>
internal sealed class SkillCooldownVision(string assets, string recognition) : IDisposable
{
    /// <summary>槽位编号从零开始，偏移以 1920 宽画面中的像素表示。</summary>
    public sealed record Hud(bool CoOp, int? ActiveSlot = null, double OffsetY = 0, string?[]? Team = null);

    /// <summary>原版单人队伍相邻角色序号之间的像素距离。</summary>
    private const int Spacing = 96;
    /// <summary>1920 像素宽时第一个序号模板的参考纵坐标。</summary>
    private const int ReferenceIndexY = 259;
    /// <summary>同一会话中仅从资源包载入一次各识别模板。</summary>
    private readonly Dictionary<string, Mat> _templates = [];
    /// <summary>复用 Paddle 单行文字模型，启动时在后台预热。</summary>
    private readonly PickItemOcr _ocr = new(Path.Combine(recognition, "PickOcr"));
    /// <summary>首次同步队伍时才载入头像模型。</summary>
    private SkillCooldownAvatarClassifier? _classifier;

    /// <summary>先确认战斗 HUD 和联机状态，再从连续的队伍编号定位出战角色。</summary>
    public Hud? Inspect(Mat frame, bool identifyTeam)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var leftTop = Region(0, 0, frame.Width / 4d, frame.Height / 4d);
        if (Find(gray, "paimon_menu", leftTop, s) is null && Find(gray, "in_domain", leftTop, s) is null)
            return null;

        if (Find(gray, "1p", Region(0, 0, frame.Width / 4d, frame.Height / 7d), s) is not null ||
            Find(gray, "p", Region(frame.Width * 0.92, frame.Height / 5d, frame.Width * 0.08,
                frame.Height / 2d - frame.Width / 7d), s, 0.785) is not null)
            return new Hud(true);

        // 单人四人队至少有三个编号。活动角色的编号可能因高亮而匹配不到。
        var party = Region(frame.Width - 65 * s, 155 * s, 35 * s, 600 * s);
        var matches = Enumerable.Range(1, 4).Select(i => Find(gray, $"index_{i}", party, s)).ToArray();
        var origins = matches.Select((rect, slot) => (Rect: rect, Y: rect?.Y - slot * Spacing * s))
            .Where(match => match.Rect.HasValue).ToArray();
        if (origins.Length < 3)
            return null;
        var origin = origins.MaxBy(candidate => origins.Count(match =>
            Math.Abs(candidate.Y!.Value - match.Y!.Value) <= 9 * s));
        if (origin.Rect is not { } anchor || origin.Y is not { } top)
            return null;

        var slots = Enumerable.Range(0, 4)
            .Select(i => Region(anchor.X, top + i * Spacing * s, 16 * s, 17 * s)).ToArray();
        var consistent = slots.Select((slot, i) =>
            matches[i] is { } hit && Math.Abs(hit.Y - slot.Y) <= 9 * s && Math.Abs(hit.X - slot.X) <= 6 * s).ToArray();
        var matchedSlots = consistent.Count(found => found);
        if (matchedSlots < 3)
            return null;

        var arrowRegion = Region(frame.Width - 240 * s, 155 * s, 210 * s, 600 * s);
        var arrow = Find(gray, "current_avatar_threshold", arrowRegion, s, binary: true);
        var active = Array.FindIndex(slots, slot => arrow is { } marker && marker.Bottom > slot.Y && marker.Y < slot.Bottom);
        // 非满队也可能有三个编号，只在出战标识确实对应缺失编号时补齐第四位。
        if (matchedSlots == 3 && (active < 0 || consistent[active]))
            return null;
        if (active < 0)
            active = FindActiveByColor(gray, slots);

        var names = identifyTeam ? slots.Select(slot => Identify(frame, slot, s)).ToArray() : null;
        return new Hud(false, active >= 0 ? active : null, top / s - ReferenceIndexY, names);
    }

    /// <summary>仅识别客户端按原版位置截取的战技冷却文字区域。</summary>
    public double? ReadNumber(Mat image)
    {
        using var mask = new Mat();
        Cv2.InRange(image, Scalar.All(230), Scalar.All(255), mask);
        var ink = Cv2.CountNonZero(mask) / (double)(mask.Width * mask.Height);
        if (ink is < 0.025 or > 0.65)
            return null;

        var result = _ocr.RecognizeLine(mask);
        if (result is not { Score: >= 0.80f } recognized)
            return null;

        var text = recognized.Text.Trim().Replace('．', '.');
        return Regex.IsMatch(text, @"^[0-9]{1,2}(\.[0-9])?$") &&
            double.TryParse(text, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var value) &&
            value is >= 0 and < 60 ? value : null;
    }

    /// <summary>匹配范围与模板尺寸沿用原版坐标，二值化用于出战箭头。</summary>
    private Rect? Find(Mat gray, string name, Rect region, double scale, double threshold = 0.8, bool binary = false)
    {
        if (!_templates.TryGetValue(name, out var template))
        {
            template = Cv2.ImRead(Path.Combine(assets, name + ".png"), ImreadModes.Grayscale);
            if (template.Empty())
            {
                template.Dispose();
                throw new FileNotFoundException($"缺少冷却提示模板：{name}");
            }
            _templates.Add(name, template);
        }

        region &= new Rect(0, 0, gray.Width, gray.Height);
        if (region.Width <= 0 || region.Height <= 0)
            return null;
        using var resized = new Mat();
        Cv2.Resize(template, resized, default, scale, scale, InterpolationFlags.Area);
        if (region.Width < resized.Width || region.Height < resized.Height)
            return null;

        using var search = new Mat(gray, region);
        using var binarySearch = new Mat();
        if (binary)
        {
            Cv2.Threshold(search, binarySearch, 200, 255, ThresholdTypes.Binary);
            Cv2.Threshold(resized, resized, 200, 255, ThresholdTypes.Binary);
        }
        var (point, score) = TemplateMatchHelper.MatchTemplate(binary ? binarySearch : search, resized, TemplateMatchModes.CCoeffNormed);
        return double.IsFinite(score) && score >= threshold
            ? new Rect(region.X + point.X, region.Y + point.Y, resized.Width, resized.Height) : null;
    }

    /// <summary>复用原版对非出战编号白底黑字的检查。仅在有唯一候选时回退到颜色判断。</summary>
    private static int FindActiveByColor(Mat gray, Rect[] slots)
    {
        var candidate = -1;
        for (var i = 0; i < slots.Length; i++)
        {
            if ((slots[i] & new Rect(0, 0, gray.Width, gray.Height)) != slots[i])
                return -1;
            using var block = new Mat(gray, slots[i]);
            using var white = new Mat();
            using var darkText = new Mat();
            Cv2.InRange(block, Scalar.All(245), Scalar.All(255), white);
            Cv2.InRange(block, Scalar.All(45), Scalar.All(60), darkText);
            if ((Cv2.CountNonZero(white) + Cv2.CountNonZero(darkText)) / (double)(slots[i].Width * slots[i].Height) > 0.35)
                continue;
            if (candidate >= 0)
                return -1;
            candidate = i;
        }
        return candidate;
    }

    /// <summary>头像区域取原版编号左侧 91 像素、上方 47 像素的方形范围。</summary>
    private string? Identify(Mat frame, Rect slot, double scale)
    {
        var region = Region(slot.X - 91 * scale, slot.Y - 47 * scale, 82 * scale, 82 * scale);
        if ((region & new Rect(0, 0, frame.Width, frame.Height)) != region)
            return null;
        using var portrait = new Mat(frame, region);
        _classifier ??= new SkillCooldownAvatarClassifier(Path.Combine(recognition, "SkillCooldown", "avatar_side_classify_sim.onnx"));
        return _classifier.Identify(portrait);
    }

    /// <summary>将随窗口缩放的识别坐标转换成像素。</summary>
    private static Rect Region(double x, double y, double width, double height) =>
        new((int)Math.Round(x), (int)Math.Round(y), (int)Math.Round(width), (int)Math.Round(height));

    /// <summary>以原版素材构造四人 HUD、队伍空白画面及联机标记，并实际载入头像和文字模型。</summary>
    public static void SelfTest(string assets, string recognition)
    {
        using var vision = new SkillCooldownVision(assets, recognition);
        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(20));
        if (vision.Inspect(frame, false) is not null)
            throw new InvalidOperationException("空白画面误识别为四人队伍。");
        Paste("paimon_menu", 18, 16);
        Paste("index_1", 1865, 259);
        Paste("index_3", 1865, 451);
        Paste("index_4", 1865, 547);
        Paste("current_avatar_threshold", 1739, 356);
        if (vision.Inspect(frame, true) is not { ActiveSlot: 1, CoOp: false, Team.Length: 4 })
            throw new InvalidOperationException("未识别到四人队伍及第二位出战角色。");
        using var scaled = new Mat();
        Cv2.Resize(frame, scaled, new Size(1280, 800), interpolation: InterpolationFlags.Area);
        Cv2.ImEncode(".jpg", scaled, out var compressed, new ImageEncodingParam(ImwriteFlags.JpegQuality, 96));
        using var reduced = Cv2.ImDecode(compressed, ImreadModes.Color);
        if (vision.Inspect(reduced, false) is not { ActiveSlot: 1, CoOp: false })
            throw new InvalidOperationException("缩放后的战技冷却 HUD 识别失败。");
        Paste("1p", 120, 84);
        if (vision.Inspect(frame, false) is not { CoOp: true })
            throw new InvalidOperationException("未识别到联机标记。");
        using var digits = new Mat(28, 64, MatType.CV_8UC3, Scalar.Black);
        Cv2.PutText(digits, "9.6", new Point(9, 22), HersheyFonts.HersheySimplex, 0.75, Scalar.White, 2);
        if (!SpinWait.SpinUntil(() => vision.ReadNumber(digits) is 9.6, TimeSpan.FromSeconds(5)))
            throw new InvalidOperationException($"战技冷却数字识别错误：{vision.ReadNumber(digits)}。");
        Console.WriteLine("战技冷却 HUD、联机判断、头像模型、数字 OCR 检查通过。");

        void Paste(string name, int x, int y)
        {
            using var png = Cv2.ImRead(Path.Combine(assets, name + ".png"), ImreadModes.Color);
            using var crop = new Mat(frame, new Rect(x, y, png.Width, png.Height));
            png.CopyTo(crop);
        }
    }

    /// <summary>释放模板和推理会话。</summary>
    public void Dispose()
    {
        foreach (var template in _templates.Values)
            template.Dispose();
        _classifier?.Dispose();
        _ocr.Dispose();
    }
}
