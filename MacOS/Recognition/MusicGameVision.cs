using System.Buffers.Binary;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>识别千音雅集的专辑、难度选择和结算界面。</summary>
internal sealed class MusicGameVision(string directory) : IDisposable
{
    /// <summary>在一个任务内复用已经缩放的原版模板。</summary>
    private readonly Dictionary<(string Name, double Scale), Mat> _templates = new();

    /// <summary>读取 BGRA 截图，并逐行返回当前界面的识别结果。</summary>
    public static int Run(string directory)
    {
        Cv2.SetNumThreads(2);
        using var vision = new MusicGameVision(directory);
        using var input = Console.OpenStandardInput();
        var header = new byte[8];
        var pixels = Array.Empty<byte>();
        var json = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        while (input.ReadByte() is var first && first >= 0)
        {
            header[0] = (byte)first;
            input.ReadExactly(header.AsSpan(1));
            var width = BinaryPrimitives.ReadInt32LittleEndian(header);
            var height = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            if (width is < 800 or > 1920 || height is < 450 or > 1080)
                throw new ArgumentException("千音雅集画面尺寸无效。");
            var length = width * height * 4;
            if (pixels.Length != length)
                pixels = new byte[length];
            input.ReadExactly(pixels);
            using var bgra = Mat.FromPixelData(height, width, MatType.CV_8UC4, pixels);
            using var bgr = bgra.CvtColor(ColorConversionCodes.BGRA2BGR);
            Console.WriteLine(JsonSerializer.Serialize(vision.Recognize(bgr), json));
            Console.Out.Flush();
        }
        return 0;
    }

    /// <summary>使用 16:10 合成画面检查界面分类及各难度的成绩归属。</summary>
    public static void SelfTest(string directory)
    {
        using var vision = new MusicGameVision(directory);
        using var frame = new Mat(1080, 1728, MatType.CV_8UC3, new Scalar(60, 55, 50));
        var empty = vision.Recognize(frame);
        if (empty.Album is not null || empty.Playing || empty.Results is not null || empty.Confirm is not null)
            throw new InvalidOperationException("千音雅集误识别空画面。");

        Place("ui_left_top_album_icon", 47, 39);
        Place("album_music_complate", 825, 336);
        Place("music_canorus", 440, 533);
        Place("btn_white_confirm", 1460, 940);
        var album = vision.Recognize(frame);
        if (album.Album is null || !album.RewardsClaimed || album.Confirm is null ||
            !album.Canorus.SequenceEqual(new[] { false, true, false, false }))
            throw new InvalidOperationException($"千音雅集专辑识别失败：{JsonSerializer.Serialize(album)}");

        frame.SetTo(new Scalar(60, 55, 50));
        Place("btn_white_confirm", 1460, 940);
        var difficulty = vision.Recognize(frame);
        if (difficulty.Album is not null || difficulty.Results is not null || difficulty.Confirm is null)
            throw new InvalidOperationException("千音雅集将难度确认按钮误判为结算返回按钮。");

        frame.SetTo(new Scalar(60, 55, 50));
        Place("btn_pause", 1620, 54);
        var playing = vision.Recognize(frame);
        if (!playing.Playing || playing.Pause is not { } pause || pause.X < 0.9 || pause.Y > 0.1 ||
            pause.Width <= 0 || pause.Height <= 0)
            throw new InvalidOperationException("千音雅集未识别演奏画面。");

        frame.SetTo(new Scalar(60, 55, 50));
        Place("btn_white_confirm", 585, 943);
        Place("btn_list", 930, 943);
        var results = vision.Recognize(frame);
        if (results.Results is null || results.Playing)
            throw new InvalidOperationException("千音雅集未识别结算画面。");
        Console.WriteLine("千音雅集 16:10 专辑、演奏、结算和难度成绩识别通过。");

        /// <summary>将原版模板放入当前合成场景。</summary>
        void Place(string name, int x, int y)
        {
            using var image = Cv2.ImRead(Path.Combine(directory, name + ".png"), ImreadModes.Color);
            using var destination = new Mat(frame, new Rect(x, y, image.Width, image.Height));
            image.CopyTo(destination);
        }
    }

    /// <summary>返回相对截图的点击位置。</summary>
    private sealed record Location(double X, double Y);

    /// <summary>暂停图标在画面中的归一化范围。</summary>
    private sealed record AreaBounds(double X, double Y, double Width, double Height);

    /// <summary>当前可用的界面信号及四档难度的最高评级。</summary>
    private sealed record Observation(Location? Album, Location? Results, Location? Confirm, bool Playing,
        bool RewardsClaimed, bool[] Canorus, AreaBounds? Pause = null);

    /// <summary>用原版搜索区匹配图标，并兼顾 16:10 按宽或按高缩放的界面。</summary>
    private Observation Recognize(Mat frame)
    {
        var width = frame.Width;
        var height = frame.Height;
        var scales = new[] { width / 1920d, height / 1080d }.Select(scale => Math.Round(scale, 2)).Distinct().ToArray();
        if (Find("btn_pause", new Rect(width * 4 / 5, 0, width / 5, height / 5)) is { } pause)
        {
            var rect = pause.Bounds;
            return new Observation(null, null, null, true, false, [],
                new AreaBounds(rect.X / (double)width, rect.Y / (double)height,
                    rect.Width / (double)width, rect.Height / (double)height));
        }

        var album = PointAt(Find("ui_left_top_album_icon", Area(0, 0, 170, 140))?.Bounds);
        var confirm = Find("btn_white_confirm", new Rect(width / 5, height / 2, width * 4 / 5, height / 2), 0.88);
        if (album is null && Find("btn_list", new Rect(width / 2, height * 4 / 5, width / 2, height / 5), 0.88)
            is { } results && (confirm is null || (results.Bounds & confirm.Value.Bounds).Width == 0 ||
            results.Score > confirm.Value.Score))
            return new Observation(null, PointAt(results.Bounds), null, false, false, []);

        var claimed = album is not null && Find("album_music_complate", Area(870, 300, 160, 120)) is not null;
        var canorus = album is null ? [] : new[] { 430, 520, 610, 690 }
            .Select(top => Find("music_canorus", Area(380, top - 5, 320, 70)) is not null).ToArray();
        return new Observation(album, null, PointAt(confirm?.Bounds), false, claimed, canorus);

        // 搜索区域对应原版 1920×1080 菜单布局，保持可变宽高下的相对位置。
        Rect Area(int x, int y, int areaWidth, int areaHeight) => new(x * width / 1920, y * height / 1080,
            areaWidth * width / 1920, areaHeight * height / 1080);
        Location? PointAt(Rect? rect) => rect is { } found
            ? new Location((found.X + found.Width / 2d) / width, (found.Y + found.Height / 2d) / height) : null;

        (Rect Bounds, double Score)? Find(string name, Rect area, double threshold = 0.83)
        {
            using var search = new Mat(frame, area);
            (Rect Bounds, double Score)? best = null;
            using var scores = new Mat();
            foreach (var scale in scales)
            {
                var template = Template(name, scale);
                if (search.Width < template.Width || search.Height < template.Height)
                    continue;
                Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed);
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var point);
                if (score >= threshold)
                {
                    threshold = score;
                    best = (new Rect(area.Location + point, template.Size()), score);
                }
            }
            return best;
        }
    }

    /// <summary>按当前内容缩放原版模板。</summary>
    private Mat Template(string name, double scale)
    {
        var key = (name, scale);
        if (_templates.TryGetValue(key, out var template))
            return template;
        using var image = Cv2.ImRead(Path.Combine(directory, name + ".png"), ImreadModes.Color);
        if (image.Empty())
            throw new FileNotFoundException("缺少千音雅集识别模板", name);
        template = image.Resize(default, scale, scale, scale < 1 ? InterpolationFlags.Area : InterpolationFlags.Linear);
        _templates.Add(key, template);
        return template;
    }

    /// <summary>释放任务期间缓存的模板图像。</summary>
    public void Dispose()
    {
        foreach (var template in _templates.Values)
            template.Dispose();
        _templates.Clear();
    }
}
