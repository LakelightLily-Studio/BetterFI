using System.Buffers.Binary;
using System.Text.Json;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>在同一工作进程内复用剧情模板，按触发状态只检查需要的画面区域。</summary>
internal sealed class AutoStoryVision(string directory) : IDisposable
{
    /// <summary>当前进程所用的窗口缩放比例和已缩放的模板。</summary>
    private readonly Dictionary<(string Name, double Scale, bool Color, bool Mask), (Mat Image, Mat? Mask)> _templates = new();

    /// <summary>接收调用方按需打包的 BGRA 游戏帧。</summary>
    public static int Run(string directory)
    {
        Cv2.SetNumThreads(2);
        using var vision = new AutoStoryVision(directory);
        using var input = Console.OpenStandardInput();
        var header = new byte[12];
        var pixels = Array.Empty<byte>();
        var json = new JsonSerializerOptions(JsonSerializerDefaults.Web);

        while (input.ReadByte() is var first && first >= 0)
        {
            header[0] = (byte)first;
            input.ReadExactly(header.AsSpan(1));
            var width = BinaryPrimitives.ReadInt32LittleEndian(header);
            var height = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
            if (width is < 320 or > 3888 || height is < 240 or > 1080)
                throw new ArgumentException("自动剧情画面尺寸无效。");

            var length = checked(width * height * 4);
            if (pixels.Length != length)
                pixels = new byte[length];
            input.ReadExactly(pixels);

            using var bgra = Mat.FromPixelData(height, width, MatType.CV_8UC4, pixels);
            var result = vision.Recognize(bgra, (Checks)header[8], (char)header[9]);
            Console.WriteLine(JsonSerializer.Serialize(result, json));
        }

        return 0;
    }

    /// <summary>验证 16:10 窗口的缩放回退、邀约掩码和空画面保护。</summary>
    public static void SelfTest(string directory)
    {
        using var vision = new AutoStoryVision(directory);
        using var frame = new Mat(1080, 1728, MatType.CV_8UC4, new Scalar(62, 56, 53, 255));
        var empty = vision.Recognize(frame, Checks.Hangout, 'F');
        if (empty.Talk || empty.Black || empty.Hangout.Count > 0)
            throw new InvalidOperationException("自动剧情误识别空画面。");

        Place("disabled_ui", 100, 46);
        Place("icon_option", 1100, 520);
        Place("icon_option", 1100, 580);
        Cv2.Rectangle(frame, new Rect(1145, 575, 105, 10), new Scalar(51, 198, 247, 255), -1);
        var dialogue = vision.Recognize(frame, Checks.Hangout, 'F');
        if (!dialogue.Talk || dialogue.Options.Count != 2 || dialogue.Options.Count(option => option.Orange) != 1 ||
            dialogue.Hangout.Count != 0)
            throw new InvalidOperationException("自动剧情未识别 16:10 窗口的两个对话选项。");

        frame.SetTo(new Scalar(62, 56, 53, 255));
        Place("disabled_ui", 100, 46);
        Place("icon_option", 1100, 520);
        Place("icon_daily_reward", 1100, 565);
        Place("icon_explore", 1100, 632);
        var dailyLabel = new Rect(1150, 583, 90, 10);
        var expeditionLabel = new Rect(1150, 647, 90, 10);
        var inactive = new Scalar(235, 235, 235, 255);
        var active = new Scalar(51, 198, 247, 255);
        Cv2.Rectangle(frame, dailyLabel, inactive, -1);
        Cv2.Rectangle(frame, expeditionLabel, inactive, -1);
        var services = vision.Recognize(frame, 0, 'F').Options.OrderBy(option => option.Y).ToArray();
        if (services.Length != 3 || services[0].Service != null || services[1].Service != "daily" ||
            services[2].Service != "expedition" || services[1].Orange || services[2].Orange)
            throw new InvalidOperationException("凯瑟琳服务图标未与普通对话选项区分，或将白字误判为高亮。");

        Cv2.Rectangle(frame, dailyLabel, active, -1);
        var available = vision.Recognize(frame, 0, 'F').Options.SingleOrDefault(option => option.Service == "daily" && option.Orange);
        if (available is null)
            throw new InvalidOperationException("凯瑟琳委托的橙色高亮未识别。");

        Cv2.Rectangle(frame, dailyLabel, inactive, -1);
        Cv2.Rectangle(frame, expeditionLabel, active, -1);
        var highlighted = vision.Recognize(frame, 0, 'F').Options.Where(option => option.Orange).ToArray();
        if (highlighted.Length != 1 || highlighted[0].Service != "expedition")
            throw new InvalidOperationException("凯瑟琳派遣应独立于白字委托识别高亮。");

        frame.SetTo(new Scalar(62, 56, 53, 255));
        Place("disabled_ui", 100, 46);
        Place("icon_option", 1320, 560);
        Place("hangout_unselected", 650, 540);
        Place("hangout_selected", 1100, 460);
        var hangout = vision.Recognize(frame, Checks.Hangout, 'F');
        if (hangout.Options.Count == 0 || hangout.Hangout.Count != 2 || hangout.Hangout.Count(option => option.Selected) != 1)
            throw new InvalidOperationException("普通选项候选不应屏蔽自动邀约分支识别。");

        Console.WriteLine("自动剧情 16:10 缩放、凯瑟琳选项识别和邀约分支检查通过。");
        return;

        void Place(string name, int x, int y)
        {
            using var icon = Cv2.ImRead(Path.Combine(directory, name + ".png"), ImreadModes.Color);
            using var destination = new Mat(frame, new Rect(x, y, icon.Width, icon.Height));
            Cv2.CvtColor(icon, destination, ColorConversionCodes.BGR2BGRA);
        }
    }

    /// <summary>由自动剧情状态机启用相应的单帧识别分支。</summary>
    [Flags]
    private enum Checks : byte
    {
        /// <summary>剧情结束后检查道具、角色和普通弹页。</summary>
        Popups = 1,
        /// <summary>检查物品提交表单和可选输入框。</summary>
        Goods = 2,
        /// <summary>检查邀约分支图标和已读跳过按钮。</summary>
        Hangout = 4,
        /// <summary>检查每日委托奖励和领取确认。</summary>
        Daily = 8,
        /// <summary>检查派遣页的全部领取按钮。</summary>
        Expedition = 16,
        /// <summary>检查放入物品的黑色确认按钮。</summary>
        GoodsConfirm = 32,
        /// <summary>检查领奖弹页的再次派遣按钮。</summary>
        ExpeditionRepeat = 64,
        /// <summary>检查交付表单的白色确认按钮。</summary>
        GoodsDeliver = 128
    }

    /// <summary>所有位置以缩放后的截图像素表示。</summary>
    /// <param name="X">左边界。</param>
    /// <param name="Y">上边界。</param>
    /// <param name="Width">区域宽度。</param>
    /// <param name="Height">区域高度。</param>
    /// <param name="Selected">邀约选项是否已选择过。</param>
    /// <param name="Orange">对话选项是否含橙色像素。</param>
    /// <param name="Service">由凯瑟琳图标识别出的服务类型。</param>
    private sealed record Box(int X, int Y, int Width, int Height, bool Selected = false, bool Orange = false, string? Service = null)
    {
        /// <summary>将 OpenCV 识别矩形转换为管道响应。</summary>
        public static Box From(Rect rect, bool selected = false, bool orange = false, string? service = null) =>
            new(rect.X, rect.Y, rect.Width, rect.Height, selected, orange, service);
    }

    /// <summary>一帧的识别结果。界面和动作的先后顺序由 Swift 运行时决定。</summary>
    private sealed class Result
    {
        /// <summary>检测到对话界面。</summary>
        public bool Talk { get; set; }
        /// <summary>检测到可以推进的部分黑屏。</summary>
        public bool Black { get; set; }
        /// <summary>检测到对话交互键。</summary>
        public bool Interaction { get; set; }
        /// <summary>检测到大地图界面。</summary>
        public bool Map { get; set; }
        /// <summary>检测到游戏主界面。</summary>
        public bool Main { get; set; }
        /// <summary>检测到提交物品表单。</summary>
        public bool GoodsScreen { get; set; }
        /// <summary>检测到每日委托原石奖励。</summary>
        public bool Reward { get; set; }
        /// <summary>检测到允许关闭的普通弹页。</summary>
        public bool ClosePage { get; set; }
        /// <summary>检测到初见角色介绍。</summary>
        public bool CharacterPopup { get; set; }
        /// <summary>道具弹页的底部三角。</summary>
        public Box? Triangle { get; set; }
        /// <summary>任务优先选项的感叹号位置。</summary>
        public Box? Exclamation { get; set; }
        /// <summary>邀约已读跳过图标的位置。</summary>
        public Box? Skip { get; set; }
        /// <summary>当前阶段对应的确认按钮。</summary>
        public Box? Confirm { get; set; }
        /// <summary>领取全部探索派遣奖励的按钮。</summary>
        public Box? Collect { get; set; }
        /// <summary>再次派遣按钮。</summary>
        public Box? Repeat { get; set; }
        /// <summary>普通选项及其 OCR 范围。</summary>
        public List<Box> Options { get; } = [];
        /// <summary>邀约选项及其已选状态。</summary>
        public List<Box> Hangout { get; } = [];
        /// <summary>待依次填写的提交物品区域。</summary>
        public List<Box> Goods { get; } = [];
    }

    /// <summary>优先检查小范围界面标识，在对话、弹页或连续操作中再扩展识别范围。</summary>
    private Result Recognize(Mat frame, Checks checks, char key)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGRA2GRAY);
        Mat? color = null;
        var w = frame.Width;
        var h = frame.Height;
        var scale = Math.Min(w / 1920d, 1);
        var bounds = new Rect(0, 0, w, h);
        var result = new Result();
        var layoutScale = scale;

        try
        {
            var talkArea = new Rect(0, 0, w / 3, h / 8);
            var alternate = Math.Min(1, h / 1080d);
            var dialog = Match("disabled_ui", talkArea, 0.8, scale);
            if (Math.Abs(alternate / scale - 1) > 0.035)
            {
                var other = Match("disabled_ui", talkArea, 0.8, alternate);
                if (other.Count > 0 && (dialog.Count == 0 || other[0].Score > dialog[0].Score + 0.01))
                {
                    dialog = other;
                    layoutScale = alternate;
                }
            }
            result.Talk = dialog.Count > 0 || Find("stop_auto", new Rect(0, 0, w / 5, h / 8), threshold: 0.86) is not null;
            if ((checks & (Checks.Daily | Checks.GoodsConfirm | Checks.GoodsDeliver)) != 0)
            {
                var center = new Rect(w / 5, h / 4, w * 3 / 5, h * 3 / 4);
                var name = checks.HasFlag(Checks.GoodsDeliver) ? "btn_white_confirm" : "btn_black_confirm";
                result.Confirm = ToBox(Find(name, center, rgb: true, threshold: 0.85));
                result.Reward = checks.HasFlag(Checks.Daily) && Find("primogem", new Rect(w / 4, h / 3, w / 2, h / 3)) is not null;
            }

            if (checks.HasFlag(Checks.Expedition))
                result.Collect = ToBox(Find("collect", new Rect(0, h * 2 / 3, w / 3, h / 3)));
            if (checks.HasFlag(Checks.ExpeditionRepeat))
                result.Repeat = ToBox(Find("re", new Rect(w / 2, h * 3 / 4, w / 3, h / 4)));
            if (result.Talk)
            {
                var choiceArea = new Rect(w / 2, h / 12, w / 3, h - h / 12);
                result.Exclamation = ToBox(Find("icon_exclamation", choiceArea, atScale: layoutScale));
                ReadOptions(choiceArea);

                if (checks.HasFlag(Checks.Hangout))
                    ReadHangout();

                if (result.Options.Count == 0 && result.Exclamation is null)
                {
                    var interaction = new Rect(w / 2 + (int)(100 * layoutScale), h / 4, (int)(275 * layoutScale), h * 3 / 5);
                    result.Interaction = Find(key is 'E' or 'G' ? key.ToString() : "F", interaction, atScale: layoutScale) is not null;
                }
                return result;
            }

            if (checks.HasFlag(Checks.Hangout))
                result.Skip = ToBox(Find("hangout_skip", new Rect(0, 0, w / 5, h / 8), threshold: 0.86));

            if ((checks & (Checks.Goods | Checks.GoodsDeliver)) != 0)
            {
                result.GoodsScreen = Find("submit_icon_exclamation", new Rect(0, 0, w, h / 4), threshold: 0.85) is not null;
                if (result.GoodsScreen && checks.HasFlag(Checks.Goods))
                    result.Goods.AddRange(FindGoods(GetColor(), scale));
            }

            if ((checks & (Checks.Popups | Checks.Expedition | Checks.ExpeditionRepeat)) != 0)
                result.Main = Find("paimon_menu", talkArea) is not null;
            if (checks.HasFlag(Checks.Popups))
            {
                result.Map = Find("MapScaleButton", ScaleRect(22, 425, 64, 225), masked: true) is not null
                    || Find("MapSettingsButton", new Rect(0, h * 9 / 10, w / 10, h / 10)) is not null;
                if (!result.Map && !result.Main)
                {
                    result.Triangle = FindTriangle(GetColor(), scale);
                    result.CharacterPopup = result.Triangle is null && IsCharacterPopup(GetColor());
                    result.ClosePage = Find("page_close", new Rect(w * 7 / 8, 0, w / 8, h / 8)) is not null
                        && Find("guiding_notes", talkArea) is null && Find("chat_history", talkArea) is null
                        && Find("valiant_chronicles", talkArea) is null;
                }
            }

            // 降采样统计黑屏比例，避免在每个待机周期遍历整幅画面。
            using var middle = new Mat(gray, new Rect(0, h / 3, w, h / 3));
            using var sampled = new Mat();
            Cv2.Resize(middle, sampled, new Size(160, 32), interpolation: InterpolationFlags.Nearest);
            var black = 1 - Cv2.CountNonZero(sampled) / (double)(sampled.Width * sampled.Height);
            result.Black = !result.Map && black is >= 0.5 and < 0.98999;
            return result;
        }
        finally
        {
            color?.Dispose();
        }

        // 按原版 1080P 坐标定义小搜索区，仅在需要比较颜色时转换整帧。
        Rect ScaleRect(int x, int y, int width, int height) =>
            new((int)(x * scale), (int)(y * scale), (int)(width * scale), (int)(height * scale));
        Mat GetColor() => color ??= frame.CvtColor(ColorConversionCodes.BGRA2BGR);
        Box? ToBox(Rect? rect) => rect is { } found ? Box.From(found) : null;

        // 单目标和多目标共用缓存，得到一个结果后屏蔽重叠位置。
        Rect? Find(string name, Rect roi, bool rgb = false, bool masked = false, double threshold = 0.8, double? atScale = null) =>
            Match(name, roi, threshold, atScale ?? layoutScale, rgb, masked)
                .Select(match => (Rect?)match.Rect).FirstOrDefault();
        List<(Rect Rect, double Score)> Match(string name, Rect roi, double threshold, double atScale, bool rgb = false, bool masked = false,
            int limit = 1, Mat? image = null)
        {
            var searchImage = image ?? (rgb ? GetColor() : gray);
            var reduced = roi & new Rect(0, 0, searchImage.Width, searchImage.Height);
            var (template, mask) = GetTemplate(name, atScale, rgb, masked);
            if (reduced.Width < template.Width || reduced.Height < template.Height)
                return [];

            using var search = new Mat(searchImage, reduced);
            using var scores = new Mat();
            if (mask is null)
                Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed);
            else
                Cv2.MatchTemplate(search, template, scores, TemplateMatchModes.CCoeffNormed, mask);
            Cv2.PatchNaNs(scores, -1);
            if (mask is not null)
                Cv2.Threshold(scores, scores, 1.001, 0, ThresholdTypes.TozeroInv);
            var matches = new List<(Rect Rect, double Score)>();
            while (matches.Count < limit)
            {
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var position);
                if (!double.IsFinite(score) || score < threshold)
                    break;

                matches.Add((new Rect(position + reduced.Location, template.Size()), score));
                if (matches.Count == limit)
                    break;

                var overlap = new Rect(position.X - template.Width + 1, position.Y - template.Height + 1,
                    template.Width * 2 - 1, template.Height * 2 - 1) & new Rect(0, 0, scores.Width, scores.Height);
                using var suppressed = new Mat(scores, overlap);
                suppressed.SetTo(Scalar.All(-1));
            }
            return matches;
        }

        // 凯瑟琳的服务图标可能直接替换普通气泡，也可能和气泡出现在同一行。
        void ReadOptions(Rect area)
        {
            var rows = Match("icon_option", area, 0.82, layoutScale, limit: 8)
                .Select(hit => (Icon: hit.Rect, Service: (string?)null)).ToList();
            foreach (var (name, service) in new[] { ("icon_daily_reward", "daily"), ("icon_explore", "expedition") })
            {
                if (Find(name, area, threshold: 0.88) is not { } icon)
                    continue;

                var index = rows.FindIndex(row => row.Service is null &&
                    Math.Abs(row.Icon.Y + row.Icon.Height / 2 - icon.Y - icon.Height / 2) <= 22 * layoutScale &&
                    Math.Abs(row.Icon.X - icon.X) <= 100 * layoutScale);
                if (index >= 0)
                    rows[index] = (rows[index].Icon, service);
                else
                    rows.Add((icon, service));
            }

            foreach (var (icon, service) in rows)
            {
                var height = (int)(40 * layoutScale);
                var textArea = new Rect(icon.Right + (int)(6 * layoutScale), icon.Y + (icon.Height - height) / 2,
                    (int)(535 * layoutScale), height) & bounds;
                if (textArea.Width < 10 || textArea.Height < 5)
                    continue;

                using var text = new Mat(GetColor(), textArea);
                using var orange = text.InRange(new Scalar(38, 180, 235), new Scalar(70, 214, 255));
                result.Options.Add(Box.From(textArea, service: service,
                    orange: Cv2.CountNonZero(orange) > textArea.Width * textArea.Height * 0.006));
            }
        }

        void ReadHangout()
        {
            // 先在半分辨率上找候选点，再回到原比例复查，避免对整幅窗口做带掩码匹配。
            using var small = gray.Resize(default, 0.5, 0.5, InterpolationFlags.Area);
            var coarseArea = new Rect(small.Width / 16, small.Height / 6, small.Width * 7 / 8, small.Height * 4 / 5);
            var candidates = new List<(Rect Rect, double Score, bool Selected)>();
            foreach (var selected in new[] { true, false })
            {
                var name = selected ? "hangout_selected" : "hangout_unselected";
                var (template, _) = GetTemplate(name, layoutScale, color: false, masked: true);
                foreach (var (coarse, _) in Match(name, coarseArea, 0.69, layoutScale / 2,
                    masked: true, limit: 10, image: small))
                {
                    var area = new Rect(coarse.X * 2 - 5, coarse.Y * 2 - 5, template.Width + 10, template.Height + 10);
                    foreach (var (icon, score) in Match(name, area, 0.84, layoutScale, masked: true))
                    {
                        var textWidth = icon.Right < w / 2 ? icon.Left - (w * 0.02)
                            : icon.Left >= w / 2 ? (w * 0.98) - icon.Right : 0;
                        if (textWidth < w / 8d)
                            continue;
                        candidates.Add((icon, score, selected));
                    }
                }
            }
            foreach (var (icon, _, selected) in candidates.OrderByDescending(candidate => candidate.Score))
            {
                if (result.Hangout.Any(previous => Math.Abs(previous.X - icon.X) < icon.Width / 2 &&
                    Math.Abs(previous.Y - icon.Y) < icon.Height / 2))
                    continue;
                result.Hangout.Add(Box.From(icon, selected));
            }

            if (result.Hangout.Count == 0)
                result.Skip = ToBox(Find("hangout_skip", new Rect(0, 0, w / 5, h / 8), atScale: layoutScale, threshold: 0.86));
        }
    }

    /// <summary>缩放变化时保留少量模板，避免调整窗口尺寸导致缓存持续增长。</summary>
    private (Mat Image, Mat? Mask) GetTemplate(string name, double scale, bool color, bool masked)
    {
        scale = Math.Round(scale, 3);
        var key = (name, scale, color, masked);
        if (_templates.TryGetValue(key, out var cached))
            return cached;
        if (_templates.Count >= 96)
            Dispose();

        using var source = Cv2.ImRead(Path.Combine(directory, name + ".png"), color ? ImreadModes.Color : ImreadModes.Grayscale);
        if (source.Empty())
            throw new FileNotFoundException("缺少自动剧情识别模板", name);
        var image = source.Resize(default, scale, scale, scale < 1 ? InterpolationFlags.Area : InterpolationFlags.Linear);
        Mat? mask = null;
        if (masked)
        {
            using var gray = color ? image.CvtColor(ColorConversionCodes.BGR2GRAY) : image.Clone();
            mask = gray.Threshold(8, 255, ThresholdTypes.Binary);
        }

        _templates.Add(key, (image, mask));
        return (image, mask);
    }

    /// <summary>识别物品表单的浅色输入框，按从左到右、从上到下返回。</summary>
    private static IEnumerable<Box> FindGoods(Mat color, double scale)
    {
        using var mask = color.InRange(new Scalar(230, 226, 217), new Scalar(236, 232, 223));
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(5, 5));
        Cv2.MorphologyEx(mask, mask, MorphTypes.Close, kernel, iterations: 2);
        Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        return contours.Select(Cv2.BoundingRect).Where(box =>
                box.Width >= 100 * scale && box.Height >= 20 * scale && box.Width < color.Width / 3
                && box.Height < color.Height / 4 && box.Y > color.Height / 8 && box.Bottom < color.Height * 5 / 6)
            .OrderBy(box => box.Y / 15).ThenBy(box => box.X).Take(4).Select(box => Box.From(box)).ToArray();
    }

    /// <summary>识别弹出道具页底部的黄色和蓝色三角形。</summary>
    private static Box? FindTriangle(Mat frame, double scale)
    {
        var size = new Size(Math.Max(12, (int)(42 * scale)), Math.Max(34, (int)(105 * scale)));
        var roi = new Rect(frame.Width / 2 - size.Width / 2, frame.Height - size.Height, size.Width, size.Height);
        using var area = new Mat(frame, roi);
        using var hsv = area.CvtColor(ColorConversionCodes.BGR2HSV);
        using var yellow = hsv.InRange(new Scalar(0, 240, 229), new Scalar(25, 255, 255));
        using var blue = hsv.InRange(new Scalar(90, 156, 145), new Scalar(99, 208, 253));
        Cv2.BitwiseOr(yellow, blue, yellow);
        Cv2.FindContours(yellow, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        foreach (var contour in contours)
        {
            var areaSize = Cv2.ContourArea(contour) / (scale * scale);
            if (areaSize is < 10 or > 55)
                continue;
            var triangle = Cv2.ApproxPolyDP(contour, 0.04 * Cv2.ArcLength(contour, true), true);
            if (triangle.Length == 3)
            {
                var box = Cv2.BoundingRect(triangle);
                return Box.From(new Rect(box.Location + roi.Location, box.Size));
            }
        }
        return null;
    }

    /// <summary>识别初见角色横幅的双色矩形和画面占比。</summary>
    private static bool IsCharacterPopup(Mat frame)
    {
        using var reduced = frame.Resize(new Size(480, 270));
        // 与原版一致，补上被立绘遮挡的横幅边缘。
        Cv2.Rectangle(reduced, new Rect(60, 99, 75, 12), new Scalar(229, 241, 245), -1);
        Cv2.Rectangle(reduced, new Rect(73, 165, 52, 10), new Scalar(101, 82, 74), -1);
        using var hsv = reduced.CvtColor(ColorConversionCodes.BGR2HSV);
        using var light = hsv.InRange(new Scalar(18, 16, 234), new Scalar(27, 19, 250));
        using var dark = hsv.InRange(new Scalar(101, 57, 95), new Scalar(118, 85, 106));
        using var combined = new Mat();
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Rect, new Size(5, 5));
        Cv2.BitwiseOr(light, dark, combined);
        Cv2.MorphologyEx(combined, combined, MorphTypes.Close, kernel);
        Cv2.MorphologyEx(combined, combined, MorphTypes.Open, kernel);
        Cv2.FindContours(combined, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        foreach (var box in contours.Select(Cv2.BoundingRect))
        {
            if (box.Height == 0 || box.Width * box.Height / (480d * 270) is <= 0.24 or >= 0.30 ||
                box.Width / (double)box.Height is < 5.6 or > 7.2 || box.Y <= 81 || box.Bottom >= 189)
                continue;
            using var lightPart = new Mat(light, box);
            using var darkPart = new Mat(dark, box);
            if (Cv2.CountNonZero(lightPart) > 0 && Cv2.CountNonZero(darkPart) > 0)
                return true;
        }
        return false;
    }

    /// <summary>释放缓存的原生图像。</summary>
    public void Dispose()
    {
        foreach (var (image, mask) in _templates.Values)
        {
            image.Dispose();
            mask?.Dispose();
        }
        _templates.Clear();
    }
}
