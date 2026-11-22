using System.Text.Json;
using System.Buffers.Binary;
using System.Runtime.InteropServices;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using OpenCvSharp;

try
{
    if (args is ["--stream", var streamTemplatePath])
    {
        using var streamTemplate = LoadGrayImage(streamTemplatePath);
        using var input = Console.OpenStandardInput();
        var header = new byte[8];
        var pixels = Array.Empty<byte>();
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        while (true)
        {
            var firstByte = input.ReadByte();
            if (firstByte < 0)
                return 0;

            header[0] = (byte)firstByte;
            input.ReadExactly(header.AsSpan(1));
            var width = BinaryPrimitives.ReadInt32LittleEndian(header);
            var height = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            if (width is < 800 or > 1920 || height is < 450 or > 1080)
                throw new ArgumentException("识别帧尺寸超出允许范围。");

            var length = checked(width * height);
            if (pixels.Length != length)
                pixels = new byte[length];
            input.ReadExactly(pixels);
            using var image = new Mat(height, width, MatType.CV_8UC1);
            Marshal.Copy(pixels, 0, image.Data, length);
            Console.WriteLine(JsonSerializer.Serialize(MatchPrompt(image, streamTemplate), options));
            Console.Out.Flush();
        }
    }

    if (args is ["--self-test", var fixturePath])
    {
        using var fixture = LoadGrayImage(fixturePath);
        using var frame = new Mat(new Size(1920, 1080), MatType.CV_8UC1, Scalar.Black);
        using (var target = new Mat(frame, new Rect(1100, 400, fixture.Width, fixture.Height)))
        {
            fixture.CopyTo(target);
        }

        var match = MatchPrompt(frame, fixture);
        if (!match.Detected || match.Count != 1 || match.X != 1100 || match.Y != 400)
            throw new InvalidOperationException($"模板匹配结果异常：{match}");

        using var resized = new Mat();
        Cv2.Resize(frame, resized, new Size(1280, 720), interpolation: InterpolationFlags.Area);
        if (MatchPrompt(resized, fixture).Count != 1)
            throw new InvalidOperationException("缩小后的帧未识别模板。");

        using var narrowerFrame = new Mat(frame, new Rect(96, 0, 1728, 1080));
        using var windowFrame = new Mat();
        Cv2.CopyMakeBorder(narrowerFrame, windowFrame, 36, 0, 0, 0, BorderTypes.Constant, Scalar.Black);
        var narrowerMatch = MatchPrompt(windowFrame, fixture);
        if (!narrowerMatch.Detected || Math.Abs(narrowerMatch.X - 1004) > 2 || Math.Abs(narrowerMatch.Y - 436) > 2)
            throw new InvalidOperationException($"带标题栏的 16:10 窗口匹配结果异常：{narrowerMatch}");

        frame.SetTo(Scalar.Black);
        using (var outside = new Mat(frame, new Rect(500, 400, fixture.Width, fixture.Height)))
        {
            fixture.CopyTo(outside);
        }
        if (MatchPrompt(frame, fixture).Detected)
            throw new InvalidOperationException("搜索区域之外的模板被误识别。");

        foreach (var row in new[] { 400, 470, 540, 610 })
        {
            using var target = new Mat(frame, new Rect(1100, row, fixture.Width, fixture.Height));
            fixture.CopyTo(target);
        }
        if (MatchPrompt(frame, fixture).Count != 4)
            throw new InvalidOperationException("多个 F 提示的计数或跨尺度去重异常。");

        Console.WriteLine("模板命中、缩放与区域排除检查通过。");
        return 0;
    }

    if (args is not [var framePath, var templatePath])
        throw new ArgumentException("用法：BetterGI.Mac.Recognition <截图 PNG> <F 键模板 PNG>");

    using var screenshot = LoadGrayImage(framePath);
    using var template = LoadGrayImage(templatePath);
    Console.WriteLine(JsonSerializer.Serialize(MatchPrompt(screenshot, template), new JsonSerializerOptions(JsonSerializerDefaults.Web)));
    return 0;
}
catch (Exception exception)
{
    Console.Error.WriteLine(exception.Message);
    return 1;
}

/// <summary>以 Windows 拾取任务的 1080P 搜索区域和默认阈值检查 F 键提示。</summary>
static PromptMatch MatchPrompt(Mat screenshot, Mat template)
{
    var aspect = screenshot.Width / (double)screenshot.Height;
    if (screenshot.Width < 800 || screenshot.Height < 450 || aspect is < 1.5 or > 1.82)
        throw new ArgumentException($"需要窗口化 16:9 或 16:10 画面，当前为 {screenshot.Width} × {screenshot.Height}。");

    using var referenceFrame = new Mat();
    var resize = Math.Min(1080d / screenshot.Height, 1);
    var size = new Size((int)Math.Round(screenshot.Width * resize), (int)Math.Round(screenshot.Height * resize));
    Cv2.Resize(screenshot, referenceFrame, size, interpolation: InterpolationFlags.Area);

    var scale = referenceFrame.Height / 1080d;
    var region = new Rect((int)(referenceFrame.Width / 2d + 105 * scale), (int)(315 * scale),
        (int)(110 * scale), (int)(460 * scale));
    using var searchArea = new Mat(referenceFrame, region);
    var position = default(Point);
    var score = double.NegativeInfinity;
    var candidates = new List<(Point Location, double Score, int Height)>();
    using var resizedTemplate = new Mat();
    foreach (var factor in new[] { 1d, 0.9d, 1.1d })
    {
        Cv2.Resize(template, resizedTemplate, default, scale * factor, scale * factor, InterpolationFlags.Linear);
        var (location, candidateScore) = TemplateMatchHelper.MatchTemplate(searchArea, resizedTemplate, TemplateMatchModes.CCoeffNormed);
        if (double.IsFinite(candidateScore) && candidateScore > score)
            (position, score) = (location, candidateScore);

        using var scores = new Mat();
        Cv2.MatchTemplate(searchArea, resizedTemplate, scores, TemplateMatchModes.CCoeffNormed);
        for (var index = 0; index < 16; index++)
        {
            Cv2.MinMaxLoc(scores, out _, out var peak, out _, out var point);
            if (!double.IsFinite(peak) || peak < 0.8)
                break;

            candidates.Add((point, peak, resizedTemplate.Height));
            var left = Math.Max(0, point.X - resizedTemplate.Width / 2);
            var top = Math.Max(0, point.Y - resizedTemplate.Height / 2);
            var right = Math.Min(scores.Width, point.X + resizedTemplate.Width / 2 + 1);
            var bottom = Math.Min(scores.Height, point.Y + resizedTemplate.Height / 2 + 1);
            using var suppressed = new Mat(scores, new Rect(left, top, right - left, bottom - top));
            suppressed.SetTo(Scalar.All(-1));
        }
    }

    var rows = new List<(Point Location, int Height)>();
    foreach (var candidate in candidates.OrderByDescending(candidate => candidate.Score))
    {
        if (rows.Any(row => Math.Abs(row.Location.Y - candidate.Location.Y) < Math.Max(row.Height, candidate.Height) * 0.7))
            continue;
        rows.Add((candidate.Location, candidate.Height));
    }
    var confidence = double.IsFinite(score) ? Math.Clamp(score, -1, 1) : 0;
    return new PromptMatch(rows.Count > 0, confidence,
        (int)Math.Round((position.X + region.X) * screenshot.Width / (double)size.Width),
        (int)Math.Round((position.Y + region.Y) * screenshot.Height / (double)size.Height), rows.Count);
}

/// <summary>读取截图或模板，拒绝无法解码的文件。</summary>
static Mat LoadGrayImage(string path)
{
    var image = Cv2.ImRead(path, ImreadModes.Grayscale);
    if (!image.Empty())
        return image;

    image.Dispose();
    throw new IOException($"无法读取图像：{path}");
}

/// <summary>输出可供 macOS 客户端解析的识别结果，坐标使用原截图像素。</summary>
internal readonly record struct PromptMatch(bool Detected, double Score, int X, int Y, int Count);
