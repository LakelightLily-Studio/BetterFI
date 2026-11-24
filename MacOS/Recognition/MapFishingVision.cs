using System.ComponentModel;
using BetterGenshinImpact.GameTask.AutoFishing;
using BetterGenshinImpact.GameTask.AutoFishing.Model;
using OpenCvSharp;
using OpenCvSharp.Dnn;

namespace BetterFI.Mac.Recognition;

/// <summary>使用现有原版 ONNX 鱼类模型、RodNet 和鱼条识别规则定位鱼群与抛竿落点。</summary>
internal sealed class MapFishingVision : IDisposable
{
    private const int InputSize = 1280;
    private readonly Net _model;

    // 顺序与原版 bgi_fish.onnx 的 names 元数据一致，鱼饵和参数仍由共享 BigFishType 提供。
    private static readonly string[] Names =
    [
        "angler", "axe marlin", "axehead", "butterflyfish", "crystal eye", "err rod",
        "heartfeather bass", "koi", "koi head", "large medaka", "magma rapidfish", "maintenance mek",
        "mauler shark", "medaka", "phony unihornfish", "pufferfish", "rapidfish", "ray", "rod",
        "secret source", "stickleback", "sunfish", "unihornfish", "snowfin", "starbloom"
    ];

    /// <summary>只在路线首次调用钓鱼动作时载入原版模型。</summary>
    public MapFishingVision(string path)
        => _model = CvDnn.ReadNetFromOnnx(path) ?? throw new IOException("无法加载原版鱼类识别模型。");

    /// <summary>用与原版相同的缩放加留边方式输入模型，再投影回截图坐标。</summary>
    public object Recognize(Mat frame)
    {
        var scale = InputSize / (double)Math.Max(frame.Width, frame.Height);
        var width = Math.Max(1, (int)Math.Round(frame.Width * scale));
        var height = Math.Max(1, (int)Math.Round(frame.Height * scale));
        var x = (InputSize - width) / 2;
        var y = (InputSize - height) / 2;
        using var input = new Mat(InputSize, InputSize, MatType.CV_8UC3, Scalar.All(114));
        using (var roi = new Mat(input, new Rect(x, y, width, height)))
            Cv2.Resize(frame, roi, new Size(width, height), interpolation: InterpolationFlags.Linear);
        using var blob = CvDnn.BlobFromImage(input, 1d / 255, new Size(InputSize, InputSize), Scalar.All(0), swapRB: true);
        _model.SetInput(blob);
        using var output = _model.Forward();
        if (output.Dims != 3 || output.Size(1) != Names.Length + 4)
            throw new InvalidOperationException("鱼类检测模型输出尺寸与原版类别不匹配。");

        var count = output.Size(2);
        using var rows = output.Reshape(1, Names.Length + 4);
        rows.GetArray(out float[] features);
        var hits = new List<Hit>();
        for (var i = 0; i < count; i++)
        {
            var label = -1;
            var confidence = 0.55f;
            for (var type = 0; type < Names.Length; type++)
            {
                var score = features[(type + 4) * count + i];
                if (score <= confidence)
                    continue;
                label = type;
                confidence = score;
            }
            if (label < 0)
                continue;
            var box = new Rect2d((features[i] - features[count * 2 + i] / 2 - x) / width,
                (features[count + i] - features[count * 3 + i] / 2 - y) / height,
                features[count * 2 + i] / width, features[count * 3 + i] / height);
            if (box.Width > 0.002 && box.Height > 0.002 && box.X is > -0.1 and < 1 && box.Y is > -0.1 and < 1)
                hits.Add(new Hit(Names[label], confidence, box));
        }

        var filtered = new List<Hit>();
        foreach (var hit in hits.OrderByDescending(hit => hit.Confidence))
            if (!filtered.Any(value => value.Name == hit.Name && Overlaps(value.Box, hit.Box)))
                filtered.Add(hit);

        var rod = filtered.FirstOrDefault(value => value.Name == "rod");
        var fish = filtered.Where(hit => hit.Name is not "rod" and not "err rod")
            .Take(32).Select(hit =>
            {
                var kind = BigFishType.FromName(hit.Name);
                var bait = typeof(BaitType).GetField(kind.BaitType.ToString())?
                    .GetCustomAttributes(typeof(DescriptionAttribute), false).OfType<DescriptionAttribute>().FirstOrDefault()?.Description;
                return new { kind.ChineseName, Bait = bait, hit.Confidence, X = hit.Center.X, Y = hit.Center.Y,
                    Aim = rod is null ? null : GetAim(rod, hit, kind.NetIndex) };
            }).ToArray();
        return new { Fish = fish, HasRod = rod is not null };
    }

    /// <summary>把经过非极大值抑制的落点和目标鱼位置送入原版 RodNet。</summary>
    private static object GetAim(Hit rod, Hit fish, int label)
    {
        var input = new RodInput
        {
            rod_x1 = rod.Box.Left * 1024, rod_x2 = rod.Box.Right * 1024,
            rod_y1 = rod.Box.Top * 576, rod_y2 = rod.Box.Bottom * 576,
            fish_x1 = fish.Box.Left * 1024, fish_x2 = fish.Box.Right * 1024,
            fish_y1 = fish.Box.Top * 576, fish_y2 = fish.Box.Bottom * 576,
            fish_label = label
        };
        var dx = (fish.Center.X - rod.Center.X) * 1024;
        var dy = (fish.Center.Y - rod.Center.Y) * 576;
        var magnitude = Math.Sqrt(dx * dx + dy * dy);
        var scores = RodNet.ComputeScores(input);
        var state = scores.All(double.IsFinite) ? Array.IndexOf(scores, scores.Max()) : -1;
        if (state == 1 && magnitude > 1)
        {
            dx *= -30 / magnitude;
            dy *= -30 / magnitude;
        }
        return new { State = state, Dx = Math.Clamp(dx / 1.5, -90, 90), Dy = Math.Clamp(dy * 1.5, -75, 75) };
    }

    /// <summary>在原版鱼饵栏的区域寻找卡片轮廓，名称由 macOS Vision 从卡片详情页读取。</summary>
    public static object[] GetBaitCenters(Mat gray)
    {
        var area = new Rect((int)(0.28 * gray.Width), (int)(0.37 * gray.Height),
            (int)(0.45 * gray.Width), (int)(0.22 * gray.Height));
        using var roi = new Mat(gray, area);
        using var edges = new Mat();
        Cv2.Canny(roi, edges, 20, 40);
        Cv2.FindContours(edges, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        return contours.Select(Cv2.BoundingRect)
            .Where(rect => rect.Width >= gray.Width * 0.052 && rect.Height > 0 && Math.Abs(rect.Width / (double)rect.Height - 0.81) < 0.07)
            .OrderBy(rect => rect.X)
            .Select(rect => (object)new { X = (area.X + rect.X + rect.Width / 2d) / gray.Width,
                Y = (area.Y + rect.Y + rect.Height / 2d) / gray.Height }).ToArray();
    }

    /// <summary>识别原版拉条的黄色游标和目标框，并按游标与目标中心判断是否按住。</summary>
    public static bool? ShouldHold(Mat frame)
    {
        var roi = new Rect(frame.Width / 5, frame.Height / 32, frame.Width * 3 / 5, frame.Height / 4);
        using var area = new Mat(frame, roi);
        using var hsv = new Mat();
        using var mask = new Mat();
        Cv2.CvtColor(area, hsv, ColorConversionCodes.BGR2HSV_FULL);
        Cv2.InRange(hsv, new Scalar(39, 43, 245), new Scalar(46, 104, 255), mask);
        Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        var boxes = contours.Where(contour => Cv2.MinAreaRect(contour).Angle % 45 <= 1)
            .Select(Cv2.BoundingRect).Where(box => box.Height >= 7 && box.Height <= roi.Height / 2).ToList();
        if (boxes.Count == 0)
            return null;
        var widest = boxes.MaxBy(box => box.Width);
        var aligned = boxes.Where(box => Math.Abs(widest.Y + widest.Height / 2d - box.Y - box.Height / 2d) < widest.Height / 5d
                && Math.Abs(widest.Height - box.Height) < widest.Height / 3d && box.Width > widest.Height / 4d)
            .OrderByDescending(box => box.Height).Take(3).OrderBy(box => box.X).ToArray();
        if (aligned.Length == 2)
        {
            var target = aligned.MaxBy(rect => rect.Width);
            var cursor = aligned.MinBy(rect => rect.Width);
            return target.Width >= 10 * cursor.Width ? cursor.X < target.X : null;
        }
        return aligned.Length == 3
            ? aligned[2].Right - aligned[1].Right > aligned[1].Left - aligned[0].Left
            : null;
    }

    /// <summary>计算两个候选框的重叠比例以去除同一种鱼的重复检测。</summary>
    private static bool Overlaps(Rect2d first, Rect2d second)
    {
        var width = Math.Max(0, Math.Min(first.Right, second.Right) - Math.Max(first.Left, second.Left));
        var height = Math.Max(0, Math.Min(first.Bottom, second.Bottom) - Math.Max(first.Top, second.Top));
        var intersection = width * height;
        return intersection > 0.45 * (first.Width * first.Height + second.Width * second.Height - intersection);
    }

    public void Dispose() => _model.Dispose();

    /// <summary>标准化到截图的识别框和类别。</summary>
    private sealed record Hit(string Name, float Confidence, Rect2d Box)
    {
        public Point2d Center => new(Box.X + Box.Width / 2, Box.Y + Box.Height / 2);
    }
}
