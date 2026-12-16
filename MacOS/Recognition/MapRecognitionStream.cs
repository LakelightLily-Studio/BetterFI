using System.Buffers.Binary;
using System.Diagnostics;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;
using BetterGenshinImpact.Core.Recognition.OpenCv.TemplateMatch;
using BetterGenshinImpact.GameTask.AutoFight.Model;
using BetterGenshinImpact.GameTask.Common.Map.MiniMap;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>为 macOS 路线执行提供小地图定位、镜头朝向、大地图范围和传送界面识别。</summary>
internal sealed class MapRecognitionStream : IDisposable
{
    private readonly string _root;
    private readonly string _uiDirectory;
    private readonly string _scene;
    private readonly string _fishModelPath;
    private MapFishingVision? _fish;
    /// <summary>从同一资源包载入的掉落物和敌人识别模型。</summary>
    private readonly string _combatWorldPath;
    /// <summary>只在开启战后扫描或需要世界识别时初始化。</summary>
    private CombatWorldVision? _combatWorld;
    /// <summary>仅在莉奈娅挖矿首次扫描矿石时初始化。</summary>
    private CombatWorldVision? _routeOre;
    private readonly string _method;
    private readonly Point2d _origin;
    private readonly double _miniScale;
    private readonly MiniMapPreprocessor _preprocessor = new();
    private readonly Dictionary<string, Mat> _uiTemplates = new();
    // 与 Windows QuickTeleportAssets 的候选传送图标一致。
    private static readonly string[] QuickTeleportIcons =
    [
        "TeleportWaypoint", "StatueOfTheSeven", "Domain", "Domain2", "ObsidianTotemPole",
        "PortableWaypoint", "Mansion", "SubSpaceWaypoint", "NodKraiMeetingPoint", "TabletOfTona",
        "MarkTransPointMoonTower", "SnezhnayaMeetingPoint", "StygianOnslaught", "TheCatsTail", "Train"
    ];
    private MapFeatureMatcher? _miniFeatures;
    private MapFeatureMatcher[]? _undergroundFeatures;
    private MapFeatureMatcher? _bigFeatures;
    private MapTemplateMatcher? _templateMatcher;
    /// <summary>队伍和战技识别只在冷却提示进程首次收到对应命令时初始化。</summary>
    private SkillCooldownVision? _skillCooldown;
    /// <summary>自动连招使用的出战角色战技分类器。</summary>
    private CombatElementalSkillVision? _elementalSkillVision;
    /// <summary>场上角色使用的爆发图标分类器。</summary>
    private CombatBurstVision? _burstVision;
    private Point2f? _lastPosition;
    /// <summary>模板漏识后，保留已由特征确认的位置，下一帧先搜索附近。</summary>
    private bool _preferRouteFeatureFallback;
    /// <summary>最近一次可信的遮罩位置和投影，仅用于同一画面范围内的地形跟踪。</summary>
    private MiniMapPose? _lastMiniMapPose;
    /// <summary>仅保留最近一次 SIFT 定位的实机画面，短时匹配时不累积漂移。</summary>
    private (MiniMapPose Pose, Mat Gray)? _miniMapReference;
    /// <summary>上次全图搜索完成的时刻，避免连续搜索拖住后续实时帧。</summary>
    private long? _lastMiniMapGlobalSearch;

    private MapRecognitionStream(string root, string uiDirectory, string scene, string method)
    {
        _scene = scene;
        _method = method;
        _root = Path.Combine(root, scene);
        _fishModelPath = Path.Combine(root, "..", "MapModels", "bgi_fish.onnx");
        _combatWorldPath = Path.Combine(root, "..", "MapModels", "bgi_world.onnx");
        _uiDirectory = uiDirectory;
        (_origin, _miniScale) = scene switch
        {
            "Teyvat" => (new Point2d(16384, 12288), 2d),
            "TheChasm" or "Enkanomiya" or "AncientSacredMountain" or "TempleOfSpace" => (new Point2d(2048, 2048), 1d),
            "SeaOfBygoneEras" => (new Point2d(6144, 3072), 1d),
            "MoonCanon" => (new Point2d(11264, 4096), 1d),
            _ => throw new ArgumentException($"未知地图：{scene}")
        };
        if (!Directory.Exists(_root))
            throw new DirectoryNotFoundException($"缺少地图资源：{scene}");
    }

    /// <summary>读取命令字节和图像帧，逐行返回 JSON，识别失败返回空值。</summary>
    public static int Run(string root, string uiDirectory, string scene, string method)
    {
        using var worker = new MapRecognitionStream(root, uiDirectory, scene, method);
        using var input = Console.OpenStandardInput();
        var header = new byte[4];
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        var combatConditions = new CombatConditionSession();
        while (input.ReadByte() is var command && command >= 0)
        {
            input.ReadExactly(header);
            var length = BinaryPrimitives.ReadInt32LittleEndian(header);
            if (command == 15 && length == 0)
            {
                worker.PrepareMiniMapMask();
                Console.WriteLine("true");
                Console.Out.Flush();
                continue;
            }
            if (length is <= 0 or > 16_000_000)
                throw new ArgumentException("地图识别帧大小超出范围。");
            var bytes = new byte[length];
            input.ReadExactly(bytes);
            if (command == 16)
            {
                Console.WriteLine(JsonSerializer.Serialize(combatConditions.Choose(bytes)));
                Console.Out.Flush();
                continue;
            }
            if (command == 22)
            {
                Console.WriteLine(JsonSerializer.Serialize(CombatComboCatalog.Read(bytes),
                    new JsonSerializerOptions(options) { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }));
                Console.Out.Flush();
                continue;
            }
            if (command == 27)
            {
                worker.SetRouteLocationHint(bytes);
                Console.WriteLine("true");
                Console.Out.Flush();
                continue;
            }
            var routeCrop = command is 30 or 31 or 32;
            if (routeCrop && bytes.Length <= 4)
                throw new ArgumentException("路线小地图缺少原始帧高或图像。");
            var windowHeight = routeCrop ? BinaryPrimitives.ReadInt32LittleEndian(bytes) : 0;
            using var image = Cv2.ImDecode(routeCrop ? bytes[4..] : bytes, ImreadModes.Color);
            if (image.Empty())
                throw new ArgumentException("无法解码地图识别帧。");
            var result = command switch
            {
                0 => worker.Locate(image, reset: false),
                1 => worker.FindMap(image),
                2 => worker.FindUi(image),
                3 => worker.Locate(image, reset: true),
                4 => worker.FindActionUi(image),
                5 => worker.InspectCombat(image),
                6 => worker.FindFishingUi(image),
                7 => worker.FindFish(image),
                8 => worker.ReadHeading(image),
                9 => worker.FindQuickTeleport(image),
                10 => worker.FindMapMask(image, showMiniMap: false),
                11 => worker.FindMapMask(image, showMiniMap: true),
                12 => worker.SkillCooldown.Inspect(image, identifyTeam: false),
                13 => worker.SkillCooldown.Inspect(image, identifyTeam: true),
                14 => worker.SkillCooldown.ReadNumber(image),
                17 => worker.InspectCombatSkills(image),
                18 => worker.SkillCooldown.Inspect(image, identifyTeam: false, allowPartialParty: true),
                19 => worker.SkillCooldown.Inspect(image, identifyTeam: true, allowPartialParty: true),
                20 => worker.FindCombatWorld(image),
                21 => FindCombatDamage(image),
                23 => InspectSandroneOverheat(image),
                24 => worker.InspectCombatElementalSkill(image),
                25 => worker.InspectRouteMotion(image),
                26 => worker.FindRouteOre(image),
                28 => worker.Locate(image, reset: false, localOnly: true),
                29 => worker.FindPlayerMapMarkers(image),
                30 or 31 or 32 when windowHeight >= image.Height && windowHeight <= 16_384 =>
                    worker.Locate(image, reset: command == 31, localOnly: command == 32, windowHeight: windowHeight),
                _ => throw new ArgumentException("未知地图识别命令。")
            };
            Console.WriteLine(JsonSerializer.Serialize(result, options));
            Console.Out.Flush();
        }
        return 0;
    }

    /// <summary>由路径起点、前一可信位置或大地图中心提供小地图搜索初值。</summary>
    private void SetRouteLocationHint(byte[] bytes)
    {
        var point = JsonSerializer.Deserialize<float[]>(bytes);
        if (point is not [var x, var y] || !float.IsFinite(x) || !float.IsFinite(y))
            throw new ArgumentException("路线定位初值无效。");
        if (_lastPosition is { } last && double.Hypot(last.X - x, last.Y - y) > 100)
            _preferRouteFeatureFallback = false;
        _lastPosition = new Point2f(x, y);
    }

    /// <summary>复用世界检测模型的坐标解码，识别原版矿石模型的单个类别。</summary>
    private CombatWorldVision.Detection[] FindRouteOre(Mat frame)
    {
        _routeOre ??= new CombatWorldVision(Path.Combine(_root, "..", "..", "MapModels", "bgi_mine.onnx"), oreOnly: true);
        return _routeOre.Detect(frame);
    }

    /// <summary>让显示比例改变时的屏幕中心与原版红温特征参考坐标对齐。</summary>
    private static bool InspectSandroneOverheat(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, frame.Height / 1080d);
        var width = (int)Math.Round(1920 * scale);
        var height = (int)Math.Round(1080 * scale);
        if (width < 320 || height < 180)
            return false;
        var rectangle = new Rect((frame.Width - width) / 2, (frame.Height - height) / 2, width, height);
        using var crop = new Mat(frame, rectangle);
        using var normalized = new Mat();
        var reference = crop;
        if (width != 1920 || height != 1080)
        {
            Cv2.Resize(crop, normalized, new Size(1920, 1080), interpolation: InterpolationFlags.Linear);
            reference = normalized;
        }
        // 无纹理的暗场会与训练用的环形色相接近，先确认准星特征区有可见结构。
        using var aim = new Mat(reference, new Rect(1088, 510, 24, 68));
        Cv2.MeanStdDev(aim, out _, out var deviation);
        return Math.Max(deviation.Val0, Math.Max(deviation.Val1, deviation.Val2)) >= 2
            && SandroneOverheat.IsDetected(reference);
    }

    /// <summary>复用图像请求管道，不加载地图特征。</summary>
    private SkillCooldownVision SkillCooldown => _skillCooldown ??= new SkillCooldownVision(
        Path.Combine(_uiDirectory, "..", "SkillCooldown"), AppContext.BaseDirectory);

    /// <summary>先确认出战角色，再读取图标，避免把菜单或其他队伍槽位误当成战技。</summary>
    private CombatElementalSkillVision.Detection? InspectCombatElementalSkill(Mat frame)
    {
        var hud = SkillCooldown.Inspect(frame, identifyTeam: false, allowPartialParty: true);
        if (hud?.ActiveSlot is not { } slot)
            return null;
        _elementalSkillVision ??= new CombatElementalSkillVision(ElementalSkillModelPath());
        return _elementalSkillVision.Inspect(frame, slot + 1);
    }

    /// <summary>由原版模型资源包提供，路径相对于识别程序。</summary>
    private static string ElementalSkillModelPath() =>
        Path.Combine(AppContext.BaseDirectory, "SkillCooldown", "e_classify_sim.onnx");

    /// <summary>从原版模型资源包读取场上角色的爆发图标模型。</summary>
    private static string BurstModelPath() =>
        Path.Combine(AppContext.BaseDirectory, "SkillCooldown", "q_classify_sim.onnx");

    /// <summary>先搜索上一帧位置，必要时重新全局定位。坐标统一转换成原版路线坐标。</summary>
    private RoutePosition? Locate(Mat frame, bool reset, bool localOnly = false, int? windowHeight = null)
    {
        if (reset)
        {
            _lastPosition = null;
            _preferRouteFeatureFallback = false;
        }
        var area = LocateMiniMapRect(frame, windowHeight);
        using var normalized = GetMiniMap(frame, area);
        var (heading, confidence) = _preprocessor.PredictRotationWithConfidence(normalized);
        using var gray = normalized.CvtColor(ColorConversionCodes.BGR2GRAY);
        using var roiMask = CreateMiniMapMask(gray.Size());
        var point = LastMiniMapFeaturePosition();
        if (localOnly && point is null)
            return null;
        var useTemplate = _method == "TemplateMatch" && _scene is "Teyvat" or "TheChasm" or "Enkanomiya";
        using var localFallback = useTemplate && _preferRouteFeatureFallback && point is not null
            ? MatchMiniMapGround(gray, roiMask, point, allowRotation: true, searchGlobalAfterMiss: false)
            : null;
        // 移动时只复核附近；漏识后由路线控制器先松键，再请求完整定位。
        if (localOnly && useTemplate && _preferRouteFeatureFallback && localFallback is null)
            return null;

        Point2f? position = null;
        if (useTemplate && localFallback is null)
        {
            _templateMatcher ??= new MapTemplateMatcher(_root);
            var (template, mask) = _preprocessor.GetMiniMapAndMask(normalized);
            using (template)
            using (mask)
                position = _templateMatcher.Match(template, mask, _lastPosition);
            _preferRouteFeatureFallback = false;
        }

        if (position is null)
        {
            using var searched = localFallback is null
                ? MatchMiniMapGround(gray, roiMask, point, allowRotation: true, searchGlobalAfterMiss: !localOnly)
                : null;
            if ((localFallback ?? searched) is { } ground)
            {
                using var terrainMask = CreateMiniMapMask(gray.Size(), outerRadius: 86, innerRadius: 30);
                if (ReadMiniMapPose(ground, gray, terrainMask, area, frame.Size(), refine: true) is { } pose)
                {
                    position = new Point2f((float)pose.Center.X, (float)pose.Center.Y);
                    _preferRouteFeatureFallback = useTemplate;
                    // 未锁定小地图时，镜头朝向要从小地图像素方向换回底图方向。
                    var rotation = Math.Atan2(-pose.Step.Y, -pose.Step.X) * 180 / Math.PI;
                    heading = (float)((heading + rotation + 360) % 360);
                }
            }
            else if (_scene is "SeaOfBygoneEras" or "AncientSacredMountain")
            {
                _undergroundFeatures ??= Directory.EnumerateFiles(_root, "*_-*_1024.webp").Order()
                    .Select(file => new MapFeatureMatcher(Path.ChangeExtension(file, null), file)).ToArray();
                foreach (var features in _undergroundFeatures)
                {
                    using var underground = features.Match(gray, roiMask, point, 0.25, 6)
                        ?? (point is null || localOnly ? null : features.Match(gray, roiMask, null, 0.25, 6));
                    if (underground is null)
                        continue;
                    position = ToMiniMapPosition(underground);
                    break;
                }
            }
        }

        if (position is not { } found || !float.IsFinite(found.X) || !float.IsFinite(found.Y))
            return null;
        _lastPosition = found;
        return new RoutePosition(found.X, found.Y, float.IsFinite(heading) ? heading : 0, float.IsFinite(confidence) ? confidence : 0);
    }

    /// <summary>只读取朝向，适用于镜头位于没有可匹配地图贴图的区域。</summary>
    private object? ReadHeading(Mat frame)
    {
        using var minimap = GetMiniMap(frame, LocateMiniMapRect(frame));
        var (heading, confidence) = _preprocessor.PredictRotationWithConfidence(minimap);
        return float.IsFinite(heading) && confidence >= 0.2 ? heading : null;
    }

    /// <summary>使用原版左上角范围截取并归一化小地图。</summary>
    private static Mat GetMiniMap(Mat frame, Rect? area = null)
    {
        using var mini = new Mat(frame, area ?? GetMiniMapRect(frame));
        var normalized = new Mat();
        var interpolation = mini.Width > 212 ? InterpolationFlags.Area : InterpolationFlags.Linear;
        Cv2.Resize(mini, normalized, new Size(212, 212), interpolation: interpolation);
        return normalized;
    }

    /// <summary>小地图提取与遮罩绘制使用同一块像素区域。</summary>
    private static Rect GetMiniMapRect(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        return new Rect((int)Math.Round(62 * scale), (int)Math.Round(19 * scale),
            (int)Math.Round(212 * scale), (int)Math.Round(212 * scale));
    }

    /// <summary>路线和遮罩使用同一个圆边检测，避免窗口标题栏或 HUD 缩放使坐标中心错位。</summary>
    private static Rect LocateMiniMapRect(Mat frame, int? windowHeight = null)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var scale = windowHeight.HasValue ? gray.Width / 1920d : Math.Min(gray.Width / 1920d, 1d);
        var expected = new Rect((int)Math.Round(62 * scale), (int)Math.Round(19 * scale),
            (int)Math.Round(212 * scale), (int)Math.Round(212 * scale));
        expected.Y += MiniMapOverlayBounds.GameContentTop(gray, windowHeight);
        return MiniMapOverlayBounds.Locate(gray, expected);
    }

    /// <summary>排除小地图外缘控件和玩家箭头，只用地图底图定位。</summary>
    private static Mat CreateMiniMapMask(Size size, int outerRadius = 72, int innerRadius = 16)
    {
        var mask = new Mat(size, MatType.CV_8U, Scalar.Black);
        var center = new Point(size.Width / 2, size.Height / 2);
        Cv2.Circle(mask, center, outerRadius, Scalar.White, -1);
        Cv2.Circle(mask, center, innerRadius, Scalar.Black, -1);
        return mask;
    }

    /// <summary>将上一帧的游戏位置换回 SIFT 特征图坐标。</summary>
    private Point2f? LastMiniMapFeaturePosition() => _lastPosition is { } last
        ? new Point2f((float)((_origin.X - last.X) * _miniScale), (float)((_origin.Y - last.Y) * _miniScale))
        : null;

    /// <summary>优先匹配附近的特征，失败时搜索整张底图。</summary>
    private Mat? MatchMiniMapGround(Mat gray, Mat mask, Point2f? nearby, bool allowRotation = false, bool searchGlobalAfterMiss = true)
    {
        _miniFeatures ??= OpenFeatures(big: false);
        var projection = allowRotation ? MapFeatureMatcher.Projection.Rotating : MapFeatureMatcher.Projection.Homography;
        return _miniFeatures.Match(gray, mask, nearby, 0.25, 6, projection)
            ?? (nearby is null || !searchGlobalAfterMiss ? null : _miniFeatures.Match(gray, mask, null, 0.25, 6, projection));
    }

    /// <summary>将已按小地图中心估计的投影转换为路线坐标。</summary>
    private Point2f ToMiniMapPosition(Mat transform)
    {
        var center = MapFeatureMatcher.Project(transform, 105.5, 105.5);
        return new Point2f((float)(_origin.X - center.X / _miniScale), (float)(_origin.Y - center.Y / _miniScale));
    }

    /// <summary>用原版大地图特征计算截图左右和上下边界对应的游戏坐标。</summary>
    private object? FindMap(Mat frame)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        if (FindBigMapControl(gray) is null)
            return null;
        return ProjectMap(frame);
    }

    /// <summary>识别大地图的高饱和青色实心玩家箭头；细线、传送标记和地图文字不参与定位。</summary>
    private UiPoint[] FindPlayerMapMarkers(Mat frame)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        if (FindBigMapControl(gray) is null)
            return [];
        var scale = Math.Min(frame.Width / 1920d, 1d);
        using var hsv = frame.CvtColor(ColorConversionCodes.BGR2HSV);
        using var cyan = new Mat();
        // 同一箭头在截图的 Display P3 和 sRGB 像素中有不同的红通道分量。
        Cv2.InRange(hsv, new Scalar(78, 112, 200), new Scalar(104, 255, 255), cyan);
        using var kernel = Cv2.GetStructuringElement(MorphShapes.Ellipse, new Size(5, 5));
        Cv2.MorphologyEx(cyan, cyan, MorphTypes.Open, kernel);
        Cv2.FindContours(cyan, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);
        var matches = new List<UiPoint>();
        foreach (var contour in contours)
        {
            var bounds = Cv2.BoundingRect(contour);
            var x = bounds.X + bounds.Width / 2d;
            var y = bounds.Y + bounds.Height / 2d;
            if (x < frame.Width * 0.16 || x > frame.Width * 0.84 || y < frame.Height * 0.12 || y > frame.Height * 0.87
                || bounds.Width < 24 * scale || bounds.Width > 55 * scale
                || bounds.Height < 24 * scale || bounds.Height > 55 * scale
                || Cv2.ContourArea(contour) / (bounds.Width * bounds.Height) is < 0.36 or > 0.85)
                continue;
            var hull = Cv2.ConvexHull(contour);
            var polygon = Cv2.ApproxPolyDP(hull, Cv2.ArcLength(hull, true) * 0.05, true);
            if (polygon.Length is < 3 or > 5 || Cv2.ContourArea(hull) > 1.23 * Cv2.ContourArea(contour))
                continue;
            var moments = Cv2.Moments(contour);
            if (moments.M00 > 0)
                matches.Add(new UiPoint(moments.M10 / moments.M00 / frame.Width, moments.M01 / moments.M00 / frame.Height));
        }
        return matches.Count <= 12 ? matches.ToArray() : [];
    }

    /// <summary>从已确认的大地图画面定位四边，供路线与遮罩共用。</summary>
    private object? ProjectMap(Mat frame, MapFeatureMatcher.Projection projection = MapFeatureMatcher.Projection.Homography)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var resize = _scene == "Teyvat" ? 0.25 : 0.65;
        using var query = new Mat();
        Cv2.Resize(gray, query, default, resize, resize, InterpolationFlags.Area);
        var features = _scene == "Teyvat" ? _bigFeatures ??= OpenFeatures(big: true) : _miniFeatures ??= OpenFeatures(big: false);
        using var transform = features.Match(query, null, null, 0.05, 45, projection);
        if (transform is null)
            return null;
        var centerX = query.Width / 2d;
        var centerY = query.Height / 2d;
        var topLeft = MapFeatureMatcher.Project(transform, 0, centerY);
        var bottomRight = MapFeatureMatcher.Project(transform, query.Width, centerY);
        var top = MapFeatureMatcher.Project(transform, centerX, 0);
        var bottom = MapFeatureMatcher.Project(transform, centerX, query.Height);
        var scale = _scene == "Teyvat" ? 0.25 : 1;
        var bounds = new { Left = _origin.X - topLeft.X / scale, Right = _origin.X - bottomRight.X / scale,
            Top = _origin.Y - top.Y / scale, Bottom = _origin.Y - bottom.Y / scale };
        if (!(new[] { bounds.Left, bounds.Right, bounds.Top, bounds.Bottom }).All(double.IsFinite)
            || bounds.Left <= bounds.Right || bounds.Top <= bounds.Bottom)
            return null;
        return bounds;
    }

    /// <summary>在靠近原版界面位置的区域匹配大地图、传送按钮和目标图标。</summary>
    private MapUi FindUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var mapControl = FindBigMapControl(gray);
        if (mapControl is null)
            return new MapUi(null, null, null, null, null, null);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        return new MapUi(
            mapControl,
            FindIcon(gray, "MapCloseButton", w - 140 * s, 8 * s, 130 * s, 95 * s, s, 0.78, false),
            FindIcon(gray, "GoTeleport", w - 625 * s, h - 150 * s, 615 * s, 145 * s, s, 0.81, false),
            FindIcon(gray, "MapChoose", w - 560 * s, 0, 280 * s, 90 * s, s, 0.78, false),
            FindIcon(gray, "TeleportWaypoint", w - 665 * s, 70 * s, 655 * s, h - 170 * s, s, 0.87, false),
            FindIcon(gray, "MapUndergroundToGroundButton", w - 140 * s, 220 * s, 130 * s, 650 * s, s, 0.82, false),
            FindAreaSelector(gray));
    }

    /// <summary>定位大地图右下角的四角星。亮星与灰环分开，旁边的地名和红点不参与匹配。</summary>
    private static UiPoint? FindAreaSelector(Mat gray)
    {
        var scale = Math.Min(gray.Width / 1920d, 1d);
        var region = new Rect(gray.Width - (int)(210 * scale), gray.Height - (int)(145 * scale),
            (int)(195 * scale), (int)(132 * scale));
        if (region.Width < 20 || region.Height < 20)
            return null;
        using var search = new Mat(gray, region);
        using var mask = new Mat();
        Cv2.Threshold(search, mask, 179, 255, ThresholdTypes.Binary);
        Cv2.FindContours(mask, out Point[][] contours, out _, RetrievalModes.External, ContourApproximationModes.ApproxSimple);

        UiPoint? match = null;
        foreach (var contour in contours)
        {
            var bounds = Cv2.BoundingRect(contour);
            if (bounds.Width < 34 * scale || bounds.Width > 80 * scale
                || bounds.Height < 34 * scale || bounds.Height > 80 * scale
                || bounds.Width / (double)bounds.Height is < 0.82 or > 1.18
                || Cv2.ContourArea(contour) / (bounds.Width * bounds.Height) is < 0.18 or > 0.42)
                continue;

            // 四条轴有亮尖角，四条对角线向内凹。常见圆形和菱形地图标记不会满足此条件。
            bool IsBright(double x, double y) => mask.At<byte>(bounds.Y + (int)Math.Round(y * (bounds.Height - 1)),
                bounds.X + (int)Math.Round(x * (bounds.Width - 1))) != 0;
            if (!IsBright(0.5, 0.5) || !IsBright(0.5, 0.16) || !IsBright(0.5, 0.84)
                || !IsBright(0.16, 0.5) || !IsBright(0.84, 0.5)
                || IsBright(0.27, 0.27) || IsBright(0.73, 0.27) || IsBright(0.27, 0.73) || IsBright(0.73, 0.73))
                continue;
            if (match is not null)
                return null;
            match = new UiPoint((region.X + bounds.X + bounds.Width / 2d) / gray.Width,
                (region.Y + bounds.Y + bounds.Height / 2d) / gray.Height);
        }
        return match;
    }

    /// <summary>只在大地图上识别直接传送按钮或已展开的候选列表。</summary>
    private QuickTeleportUi FindQuickTeleport(Mat frame)
    {
        using var normalized = NormalizeMapMaskFrame(frame);
        using var gray = normalized.CvtColor(ColorConversionCodes.BGR2GRAY);
        var (w, h, s) = (gray.Width, gray.Height, gray.Width / 1920d);
        if (!IsBigMap(gray))
            return new QuickTeleportUi(false, null, []);

        var teleport = FindIcon(gray, "GoTeleport", w - 500 * s, h - 120 * s, 160 * s, 115 * s, s, 0.85, false);
        if (teleport is not null
            || FindIcon(gray, "MapCloseButton", w - 114 * s, 12 * s, 72 * s, 72 * s, s, 0.83, false) is not null
            || FindIcon(gray, "MapChoose", w - 490 * s, 0, 122 * s, 78 * s, s, 0.83, false) is not null)
            return new QuickTeleportUi(true, teleport, []);

        return new QuickTeleportUi(true, null, FindTeleportLabels(gray, s));
    }

    /// <summary>使用原版地图控件和派蒙图标区分两种遮罩，其他界面返回空。</summary>
    private MapMaskUi FindMapMask(Mat frame, bool showMiniMap)
    {
        using var normalized = NormalizeMapMaskFrame(frame);
        using var windowGray = normalized.CvtColor(ColorConversionCodes.BGR2GRAY);
        var top = MiniMapOverlayBounds.GameContentTop(windowGray);
        if (top == 0)
            return FindMapMaskInGame(normalized, windowGray, showMiniMap);

        var area = new Rect(0, top, normalized.Width, normalized.Height - top);
        using var game = new Mat(normalized, area);
        using var gray = new Mat(windowGray, area);
        var result = FindMapMaskInGame(game, gray, showMiniMap);
        return result with { Content = new UiRegion(0, top / (double)normalized.Height, 1, area.Height / (double)normalized.Height) };
    }

    /// <summary>只在游戏画面内识别地图，标题栏位置由调用者投影回整帧。</summary>
    private MapMaskUi FindMapMaskInGame(Mat frame, Mat gray, bool showMiniMap)
    {
        if (IsBigMap(gray))
        {
            ResetMiniMapTracking(keepReference: showMiniMap);
            return new MapMaskUi(ProjectMap(frame, MapFeatureMatcher.Projection.AxisAligned), null, MapMaskStatus.BigMap);
        }
        if (!showMiniMap)
        {
            ResetMiniMapTracking();
            return new MapMaskUi(null, null, MapMaskStatus.Disabled);
        }

        var scale = gray.Width / 1920d;
        var mainHud = FindIcon(gray, "paimon_menu", 0, 0, 145 * scale, 130 * scale, scale, 0.82, false)
            ?? FindIcon(gray, "paimon_menu", 0, 0, gray.Width / 4d, gray.Height / 4d, scale, 0.82, false);
        if (mainHud is null)
        {
            var pageClose = FindIcon(gray, "page_close_white", gray.Width - 130 * scale, 0, 130 * scale, 110 * scale, scale, 0.85, false);
            if (pageClose is not null)
                ResetMiniMapTracking(keepReference: true);
            return new MapMaskUi(null, null, pageClose is null ? MapMaskStatus.MainHudNotFound : MapMaskStatus.OtherInterface);
        }

        var mini = FindMiniMapMask(gray);
        var status = mini is null ? MapMaskStatus.TerrainNotFound
            : mini.Tracked ? MapMaskStatus.Tracked : MapMaskStatus.Located;
        return new MapMaskUi(null, mini, status);
    }

    /// <summary>离开主界面时暂停跟踪，返回后可以用当前小地图地形复核保留的参考帧。</summary>
    private void ResetMiniMapTracking(bool keepReference = false)
    {
        _lastMiniMapPose = null;
        _lastMiniMapGlobalSearch = null;
        if (!keepReference)
        {
            _miniMapReference?.Gray.Dispose();
            _miniMapReference = null;
        }
    }

    /// <summary>在不占用任何实时画面的情况下准备小地图首次定位所需的索引。</summary>
    private void PrepareMiniMapMask()
    {
        (_miniFeatures ??= OpenFeatures(big: false)).PrepareGlobalSearch();
    }

    /// <summary>返回小地图的实际中心、朝向和可视范围，供浮窗对齐标点。</summary>
    private MiniMaskViewport? FindMiniMapMask(Mat frame)
    {
        var rect = GetMiniMapRect(frame);
        if (rect.Width < 2 || rect.Right > frame.Width || rect.Bottom > frame.Height)
            return null;
        rect = MiniMapOverlayBounds.Locate(frame, rect);

        using var normalized = GetMiniMap(frame, rect);
        using var terrainMask = CreateMiniMapMask(normalized.Size(), outerRadius: 86, innerRadius: 30);
        var frameSize = frame.Size();
        var returningToMiniMap = _lastMiniMapPose is null && _miniMapReference is not null;
        if (returningToMiniMap && TrackMiniMapPose(normalized, terrainMask, rect, frameSize) is { } resumed)
            return StoreMiniMapViewport(resumed);

        using var mask = CreateMiniMapMask(normalized.Size());
        // 尝试附近地形，再决定是否让全图搜索占用识别进程。
        var nearby = LastMiniMapFeaturePosition();
        using var local = nearby is { } hint
            ? MatchMiniMapGround(normalized, mask, hint, allowRotation: true, searchGlobalAfterMiss: false)
            : null;
        var justSearched = _lastMiniMapGlobalSearch is { } lastSearch
            && Stopwatch.GetElapsedTime(lastSearch).TotalMilliseconds < 450;
        if (local is not null
            && ReadMiniMapPose(local, normalized, terrainMask, rect, frameSize, refine: !justSearched) is { } located)
            return StoreMiniMapViewport(located, normalized);

        if (!returningToMiniMap && TrackMiniMapPose(normalized, terrainMask, rect, frameSize) is { } tracked)
            return StoreMiniMapViewport(tracked);

        if (justSearched || (_lastMiniMapPose is { } recent && Stopwatch.GetElapsedTime(recent.VerifiedAt).TotalMilliseconds < 200))
            return null;

        using var global = MatchMiniMapGround(normalized, mask, null, allowRotation: true);
        // 先交付 SIFT 位置，让新帧有机会绘制，再按需加载精修用的分层底图。
        var found = global is null ? null : ReadMiniMapPose(global, normalized, terrainMask, rect, frameSize, refine: false);
        _lastMiniMapGlobalSearch = Stopwatch.GetTimestamp();
        return found is { } pose ? StoreMiniMapViewport(pose, normalized) : null;
    }

    /// <summary>从 SIFT 变换读出世界坐标并尝试亚像素校正。</summary>
    private MiniMapPose? ReadMiniMapPose(Mat transform, Mat normalized, Mat terrainMask, Rect rect, Size frameSize, bool refine)
    {
        // OpenCV 的整数坐标在像素中心，212 像素宽的裁剪区域的几何中心是 105.5。
        var middle = (normalized.Width - 1) / 2d;
        var sample = MapFeatureMatcher.Project(transform, middle, middle);
        var center = new Point2d(_origin.X - sample.X / _miniScale, _origin.Y - sample.Y / _miniScale);
        var step = new Point2d(-transform.At<double>(0, 0) / _miniScale, -transform.At<double>(1, 0) / _miniScale);
        if (!double.IsFinite(center.X) || !double.IsFinite(center.Y) || !double.IsFinite(step.X) || !double.IsFinite(step.Y))
            return null;

        if (refine)
        {
            try
            {
                _templateMatcher ??= new MapTemplateMatcher(_root);
                center = _templateMatcher.RefineOverlayCenter(normalized, terrainMask, center, step, loadInBackground: true);
            }
            catch (OpenCVException)
            {
                // 底图无法用于复核时仍可绘制特征匹配得到的位置。
            }
        }
        return new MiniMapPose(center, step, rect, frameSize, normalized.Width, Stopwatch.GetTimestamp());
    }

    /// <summary>验证新帧地形后，才用上一笔位置和方向恢复定位。</summary>
    private MiniMapPose? TrackMiniMapPose(Mat normalized, Mat terrainMask, Rect rect, Size frameSize)
    {
        try
        {
            // 每次都直接与 SIFT 验证过的实机画面比较，因此连续跟踪不会累积误差。
            if (_miniMapReference is { } reference && reference.Pose.FrameSize == frameSize
                && AlignMiniMapPose(reference.Pose, rect) is { } aligned
                && MapTemplateMatcher.TrackOverlayFrame(normalized, terrainMask, reference.Gray, aligned.Scale, aligned.Offset) is { } offset)
            {
                var pose = aligned.Pose;
                var moved = OffsetMiniMapCenter(pose, offset);
                return pose with { Center = moved };
            }
            if (_lastMiniMapPose is not { } last || last.FrameSize != frameSize
                || Stopwatch.GetElapsedTime(last.VerifiedAt).TotalMilliseconds >= 900
                || AlignMiniMapPose(last, rect) is not { } seed)
                return null;

            var center = _templateMatcher?.TrackOverlayCenter(normalized, terrainMask,
                seed.Pose.Center, seed.Pose.Step, loadInBackground: true);
            return center is { } found ? seed.Pose with { Center = found } : null;
        }
        catch (OpenCVException)
        {
            return null;
        }
    }

    /// <summary>补偿圆边估计的小幅变化，让参考图和新的裁剪范围使用同一组坐标。</summary>
    private static (MiniMapPose Pose, double Scale, Point2d Offset)? AlignMiniMapPose(MiniMapPose pose, Rect rect)
    {
        var scale = rect.Width / (double)pose.Area.Width;
        var dx = (rect.X - pose.Area.X + (rect.Width - pose.Area.Width) / 2d) * pose.SampleSize / pose.Area.Width;
        var dy = (rect.Y - pose.Area.Y + (rect.Height - pose.Area.Height) / 2d) * pose.SampleSize / pose.Area.Width;
        if (Math.Abs(scale - 1) > 0.03 || double.Hypot(dx, dy) > 6)
            return null;

        var offset = new Point2d(dx, dy);
        var center = OffsetMiniMapCenter(pose, offset);
        var step = new Point2d(pose.Step.X * scale, pose.Step.Y * scale);
        return (pose with { Center = center, Step = step, Area = rect }, scale, offset);
    }

    /// <summary>将参考帧内的像素位移换算为旋转后的小地图世界坐标。</summary>
    private static Point2d OffsetMiniMapCenter(MiniMapPose pose, Point2d offset) =>
        new(pose.Center.X + offset.X * pose.Step.X - offset.Y * pose.Step.Y,
            pose.Center.Y + offset.X * pose.Step.Y + offset.Y * pose.Step.X);

    /// <summary>发布当前帧的变换，并留下下一帧局部定位的已验证位置。</summary>
    private MiniMaskViewport StoreMiniMapViewport(MiniMapPose pose, Mat? reference = null)
    {
        if (reference is not null)
        {
            var gray = reference.Clone();
            _miniMapReference?.Gray.Dispose();
            _miniMapReference = (pose, gray);
        }
        _lastMiniMapPose = pose;
        _lastPosition = new Point2f((float)pose.Center.X, (float)pose.Center.Y);
        var right = new UiPoint(pose.Step.X * pose.SampleSize / 2, pose.Step.Y * pose.SampleSize / 2);
        var area = new UiRegion(pose.Area.X / (double)pose.FrameSize.Width, pose.Area.Y / (double)pose.FrameSize.Height,
            pose.Area.Width / (double)pose.FrameSize.Width, pose.Area.Height / (double)pose.FrameSize.Height);
        return new MiniMaskViewport(new UiPoint(pose.Center.X, pose.Center.Y), right, area, Tracked: reference is null);
    }

    /// <summary>按比例缩放原生像素，传送和遮罩都用 1920 像素宽的基准。</summary>
    private static Mat NormalizeMapMaskFrame(Mat frame)
    {
        const int referenceWidth = 1920;
        if (frame.Width <= referenceWidth)
            return new Mat(frame, new Rect(0, 0, frame.Width, frame.Height));
        var normalized = new Mat();
        var height = (int)Math.Round(frame.Height * (referenceWidth / (double)frame.Width));
        Cv2.Resize(frame, normalized, new Size(referenceWidth, height), interpolation: InterpolationFlags.Area);
        return normalized;
    }

    /// <summary>按图标轮廓判断大地图，防止背景纯色造成掩膜匹配误报。</summary>
    private bool IsBigMap(Mat gray) => FindBigMapControl(gray) is not null;

    /// <summary>缩放滑块和左下角设置是大地图专用控件，普通关闭按钮不作为开图依据。</summary>
    private UiPoint? FindBigMapControl(Mat gray)
    {
        var s = Math.Min(gray.Width / 1920d, 1d);
        return FindIcon(gray, "MapScaleButton", 26 * s, 400 * s, 48 * s, 280 * s, s, 0.79, false)
            ?? FindIcon(gray, "MapSettingsButton", 20 * s, gray.Height - 104 * s, 70 * s, 84 * s, s, 0.85, false);
    }

    /// <summary>将候选图标右方的文字区域按从上到下的顺序交给 OCR。</summary>
    private IReadOnlyList<UiRegion> FindTeleportLabels(Mat gray, double scale)
    {
        var s = scale;
        var bounds = new Rect(0, 0, gray.Width, gray.Height);
        var icons = new Rect(gray.Width - (int)(650 * s), (int)(100 * s),
            (int)(50 * s), gray.Height - (int)(200 * s)) & bounds;
        if (icons.Width < 2 || icons.Height < 2)
            return [];
        using var search = new Mat(gray, icons);
        using var resized = new Mat();
        using var scores = new Mat();
        var matches = new List<(Rect Icon, double Score)>();
        foreach (var name in QuickTeleportIcons)
        {
            var template = GetUiTemplate(name);
            if (template.Empty())
                continue;
            Cv2.Resize(template, resized, default, s, s, InterpolationFlags.Area);
            if (resized.Width > search.Width || resized.Height > search.Height)
                continue;
            Cv2.MatchTemplate(search, resized, scores, TemplateMatchModes.CCoeffNormed);
            for (var attempt = 0; attempt < 16; attempt++)
            {
                Cv2.MinMaxLoc(scores, out _, out var score, out _, out var position);
                if (score < 0.80 || !double.IsFinite(score))
                    break;
                matches.Add((new Rect(icons.X + position.X, icons.Y + position.Y, resized.Width, resized.Height), score));
                var top = Math.Max(0, position.Y - resized.Height / 2);
                var bottom = Math.Min(scores.Height, position.Y + resized.Height / 2 + 1);
                using var row = scores.RowRange(top, bottom);
                row.SetTo(Scalar.All(-1));
            }
        }

        var rows = new List<Rect>();
        foreach (var (icon, _) in matches.OrderByDescending(match => match.Score))
        {
            if (rows.All(row => Math.Abs(MidY(row) - MidY(icon)) > 18 * s))
                rows.Add(icon);
        }
        return rows.OrderBy(MidY).Take(16).Select(icon =>
        {
            var label = new Rect(icon.Right, icon.Y - (int)(8 * s), (int)(200 * s), icon.Height + (int)(16 * s)) & bounds;
            return new UiRegion(label.X / (double)gray.Width, label.Y / (double)gray.Height,
                label.Width / (double)gray.Width, label.Height / (double)gray.Height);
        }).ToArray();
    }

    /// <summary>候选图标用中心行去重，不受图标本身的高矮影响。</summary>
    private static double MidY(Rect icon) => icon.Y + icon.Height / 2d;

    /// <summary>使用原版菜单、确认和加载模板核验带界面跳转的路线动作。</summary>
    private object FindActionUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        return new
        {
            Main = FindIcon(gray, "paimon_menu", 0, 0, 95 * scale, 105 * scale, scale, 0.82, false),
            Menu = FindIcon(gray, "menu_bag", 0, 0, w / 2d, h, scale, 0.84, false),
            Close = FindIcon(gray, "page_close_white", w - 130 * scale, 0, 130 * scale, 110 * scale, scale, 0.85, false),
            ExitConfirm = FindIcon(gray, "confirm", w * 0.48, h * 0.43, w * 0.50, h * 0.54, scale, 0.84, false),
            EnterGame = FindIcon(gray, "exit_welcome", 0, h * 0.5, w, h * 0.5, scale, 0.86, false),
            Wonderland = FindIcon(gray, "wonderland_close", w * 0.68, 0, w * 0.32, h * 0.3, scale, 0.86, false),
            Confirm = FindIcon(gray, "btn_black_confirm", w * 0.35, h * 0.36, w * 0.64, h * 0.63, scale, 0.85, false),
            BackToTeyvat = FindIcon(gray, "btn_back_teyvat", 0, h * 0.5, w * 0.65, h * 0.5, scale, 0.85, false),
            PartyChoose = FindIcon(gray, "party_btn_choose_view", 0, h * 0.65, w * 0.30, h * 0.35, scale, 0.83, false),
            PartyList = FindIcon(gray, "party_btn_delete", w * 0.25, h - 125 * scale, w * 0.5, 125 * scale, scale, 0.86, false),
            PartyListConfirm = FindIcon(gray, "btn_white_confirm", 0, h * 0.70, w * 0.25, h * 0.30, scale, 0.85, false),
            PartyApply = FindIcon(gray, "btn_white_confirm", w * 0.75, h * 0.70, w * 0.25, h * 0.30, scale, 0.85, false),
            LowHealth = IsLowHealth(frame, scale)
        };
    }

    /// <summary>在底部血条位置按原版红色范围判断当前角色是否低血量。</summary>
    private static bool IsLowHealth(Mat frame, double scale)
    {
        var x = (int)Math.Round(frame.Width / 2d - 152 * scale);
        var y = (int)Math.Round(frame.Height - 70 * scale);
        using var region = new Mat(frame, new Rect(Math.Max(0, x - 9), Math.Max(0, y - 3), 18, 7));
        using var mask = new Mat();
        Cv2.InRange(region, new Scalar(74, 74, 237), new Scalar(107, 107, 255), mask);
        return Cv2.CountNonZero(mask) >= 11;
    }

    /// <summary>复用原版 Space/X 模板和四叶印提示采样点，按窗口底部定位 HUD。</summary>
    private RouteMotion InspectRouteMotion(Mat frame)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var x = frame.Width - 350 * scale;
        var y = frame.Height - 70 * scale;
        var space = FindIcon(gray, "key_space", x, y, 200 * scale, 70 * scale, scale, 0.8, false) is not null;
        var climb = space && FindIcon(gray, "key_x", x, y, 200 * scale, 70 * scale, scale, 0.8, false) is not null;
        return new RouteMotion(space && !climb, climb, HasFourLeafPrompt(frame, scale));
    }

    /// <summary>小地图行走动作使用的队伍外 HUD 提示。</summary>
    private sealed record RouteMotion(bool Flying, bool Climbing, bool Leaf);

    /// <summary>四叶印的 T 提示会随联机及输入布局左右移动。</summary>
    private static bool HasFourLeafPrompt(Mat frame, double scale)
    {
        ReadOnlySpan<Point> points = [new(0, 80), new(8, 39), new(0, 93), new(0, 70)];
        foreach (var offset in new[] { 420, 300, 524 })
        {
            var allWhite = true;
            foreach (var point in points)
            {
                var x = frame.Width - (int)Math.Round((offset - point.X) * scale);
                var y = frame.Height - (int)Math.Round(point.Y * scale);
                if (x < 0 || x >= frame.Width || y < 0 || y >= frame.Height)
                {
                    allWhite = false;
                    break;
                }
                var color = frame.At<Vec3b>(y, x);
                if (color.Item0 >= 245 && color.Item1 >= 245 && color.Item2 >= 245)
                    continue;
                allWhite = false;
                break;
            }
            if (allWhite)
                return true;
        }
        return false;
    }

    /// <summary>确认游戏 HUD 后才查找敌人，避免把菜单或剧情中的红色图形当成血条。</summary>
    private CombatUi InspectCombat(Mat frame)
    {
        using var gray = frame.CvtColor(ColorConversionCodes.BGR2GRAY);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var playable = FindIcon(gray, "paimon_menu", 0, 0, frame.Width / 4d, frame.Height / 4d,
                           scale, 0.82, false) is not null ||
                       FindIcon(gray, "in_domain", 0, 0, frame.Width / 4d, frame.Height / 4d,
                           scale, 0.82, false) is not null;
        if (playable)
        {
            var experience = HasEliteExperience(frame, gray, scale);
            var target = FindCombatTarget(frame, scale, out var bounds);
            return new CombatUi(true, target, bounds, false, false, experience, IsSwimming(frame, scale), false);
        }

        // 原版以白块和黄色编队进度条同时出现确认可以换队。坐标以画面水平中心为基准。
        var x = frame.Width / 2d - 192 * scale;
        var y = (int)Math.Round(50 * scale);
        var white = frame.At<Vec3b>(y, (int)Math.Round(x));
        var yellow = frame.At<Vec3b>(y, (int)Math.Round(x + 22 * scale));
        var loading = white.Item0 >= 240 && white.Item1 >= 240 && white.Item2 >= 240 &&
                      yellow.Item0 <= 100 && yellow.Item1 >= 200 && yellow.Item2 >= 200;
        var party = !loading && FindIcon(gray, "party_btn_choose_view", 0, frame.Height * 0.65,
            frame.Width * 0.30, frame.Height * 0.35, scale, 0.83, false) is not null;
        var revive = !loading && !party && FindIcon(gray, "fight_confirm", frame.Width * 0.2, frame.Height * 0.42,
            frame.Width * 0.6, frame.Height * 0.49, scale, 0.86, false) is not null;
        return new CombatUi(false, null, null, loading, party, false, false, revive);
    }

    /// <summary>按原版模板和左侧经验值字样的特征色共同确认精英经验。</summary>
    private bool HasEliteExperience(Mat frame, Mat gray, double scale)
    {
        foreach (var name in new[] { "experience_57", "experience_58", "experience_60" })
        {
            var match = FindIcon(gray, name, frame.Width * 0.145, frame.Height * 0.5,
                frame.Width * 0.025, frame.Height * 0.22, scale, 0.90, true);
            if (match is null)
                continue;
            var template = GetUiTemplate(name);
            // FindIcon 返回模板中点。原版色样以模板左上角为基准向左取 147 个参考像素。
            var x = (int)Math.Round(match.X * frame.Width - Math.Round(template.Width * scale) / 2 - 147 * scale);
            var y = (int)Math.Round(match.Y * frame.Height - Math.Round(template.Height * scale) / 2);
            var radius = scale < 1 ? 1 : 0;
            var probe = new Rect(x - radius, y - radius, radius * 2 + 1, radius * 2 + 1)
                & new Rect(0, 0, frame.Width, frame.Height);
            if (probe.Width <= 0 || probe.Height <= 0)
                continue;
            using var pixels = new Mat(frame, probe);
            using var mask = new Mat();
            Cv2.InRange(pixels, new Scalar(200, 200, 150), new Scalar(255, 255, 200), mask);
            if (Cv2.CountNonZero(mask) > 0)
                return true;
        }
        return false;
    }

    /// <summary>战斗画面、敌方血条及编队探测的可见状态。</summary>
    private sealed record CombatUi(bool Playable, UiPoint? Target, UiRegion? TargetBounds, bool PartyLoading,
        bool PartyOpen, bool EliteExperience, bool Swimming, bool ReviveCandidate);

    /// <summary>归一化元素色命中的伤害数字框。</summary>
    private static UiRegion? FindCombatDamage(Mat frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        return CombatDamageVision.Find(frame, scale) is { } box
            ? new UiRegion(box.X / (double)frame.Width, box.Y / (double)frame.Height,
                box.Width / (double)frame.Width, box.Height / (double)frame.Height) : null;
    }

    /// <summary>识别右下角鼠标/游泳图标中，与原版一致的黄色区域。</summary>
    private static bool IsSwimming(Mat frame, double scale)
    {
        var rect = new Rect(frame.Width - (int)Math.Round(101 * scale), frame.Height - (int)Math.Round(55 * scale),
            Math.Max(1, (int)Math.Round(9 * scale)), Math.Max(1, (int)Math.Round(11 * scale)));
        rect &= new Rect(0, 0, frame.Width, frame.Height);
        if (rect.Width == 0 || rect.Height == 0)
            return false;
        using var crop = new Mat(frame, rect);
        using var mask = new Mat();
        Cv2.InRange(crop, new Scalar(39, 223, 242), new Scalar(44, 233, 255), mask);
        return Cv2.CountNonZero(mask) > 0;
    }

    /// <summary>运行原版世界模型，供战后拾取和真值检测使用。</summary>
    private CombatWorldVision.Detection[] FindCombatWorld(Mat frame)
    {
        _combatWorld ??= new CombatWorldVision(_combatWorldPath);
        return _combatWorld.Detect(frame);
    }

    /// <summary>场上角色读取爆发图标，后台角色通过队伍栏的能量圆环判断。</summary>
    private object InspectCombatSkills(Mat frame)
    {
        var hud = SkillCooldown.Inspect(frame, identifyTeam: false, allowPartialParty: true);
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var burstReady = new List<int>();
        for (var slot = 0; hud?.ActiveSlot is int active && slot < hud.SlotCount; slot++)
        {
            if (active == slot)
            {
                _burstVision ??= new CombatBurstVision(BurstModelPath());
                if (_burstVision.IsReady(frame))
                    burstReady.Add(slot + 1);
                continue;
            }
            var area = new Rect((int)(frame.Width - 336 * scale), (int)((216 + hud.SlotSpacing * slot + hud.OffsetY) * scale),
                (int)(64 * scale), (int)(84 * scale)) & new Rect(0, 0, frame.Width, frame.Height);
            if (area.Width < 10 || area.Height < 10)
                continue;
            using var crop = new Mat(frame, area);
            using var gray = crop.CvtColor(ColorConversionCodes.BGR2GRAY);
            var brightness = Cv2.Mean(gray).Val0;
            using var edges = new Mat();
            Cv2.Canny(gray, edges, brightness * 0.9, brightness * 2);
            if (Cv2.HoughCircles(edges, HoughModes.Gradient, 1.2, Math.Max(1, 20 * scale), 90, 25,
                Math.Max(1, (int)(25 * scale)), Math.Max(2, (int)(34 * scale))).Length > 0)
                burstReady.Add(slot + 1);
        }
        return new { ActiveSlot = hud?.ActiveSlot, BurstReady = burstReady, LowHealth = IsLowHealth(frame, scale) };
    }

    /// <summary>在原版血条搜索区域提取连续的红色色带。</summary>
    private static UiPoint? FindCombatTarget(Mat frame, double s, out UiRegion? bounds)
    {
        bounds = null;
        var rect = new Rect((int)(200 * s), 0, (int)(1300 * s), Math.Min((int)(900 * s), frame.Height));
        if (rect.Width <= 0 || rect.Height <= 0)
            return null;
        using var crop = new Mat(frame, rect);
        using var mask = new Mat();
        Cv2.InRange(crop, new Scalar(78, 78, 237), new Scalar(105, 105, 255), mask);
        using var labels = new Mat();
        using var stats = new Mat();
        using var centroids = new Mat();
        var count = Cv2.ConnectedComponentsWithStats(mask, labels, stats, centroids,
            PixelConnectivity.Connectivity4, MatType.CV_32S);
        UiPoint? nearest = null;
        var distance = double.PositiveInfinity;
        for (var i = 1; i < count; i++)
        {
            var width = stats.At<int>(i, 2);
            var height = stats.At<int>(i, 3);
            if (width < 18 * s || height < 2 * s || height > 15 * s || width < height * 5)
                continue;

            var point = new UiPoint((rect.X + centroids.At<double>(i, 0)) / frame.Width,
                                   centroids.At<double>(i, 1) / frame.Height);
            if (Math.Abs(point.X - 0.5) < distance)
            {
                nearest = point;
                bounds = new UiRegion((rect.X + stats.At<int>(i, 0)) / (double)frame.Width,
                    stats.At<int>(i, 1) / (double)frame.Height, width / (double)frame.Width, height / (double)frame.Height);
                distance = Math.Abs(point.X - 0.5);
            }
        }
        return nearest;
    }

    /// <summary>检查鱼饵与抛竿界面，同时给出拉条所需的鼠标方向。</summary>
    private object FindFishingUi(Mat frame)
    {
        using var gray = new Mat();
        Cv2.CvtColor(frame, gray, ColorConversionCodes.BGR2GRAY);
        var s = Math.Min(frame.Width / 1920d, 1d);
        var w = frame.Width;
        var h = frame.Height;
        var exit = FindIcon(gray, "exit_fishing", w - 150 * s, h - 160 * s, 150 * s, 160 * s, s, 0.8, false);
        return new
        {
            Exit = exit,
            Bait = FindIcon(gray, "switch_bait", w * 0.5, h * 0.75, w * 0.5, h * 0.25, s, 0.76, false),
            Wait = FindIcon(gray, "wait_bite", w * 0.75, h * 0.5, w * 0.25, h * 0.5, s, 0.76, false),
            Lift = FindIcon(gray, "lift_rod", w * 0.75, h * 0.5, w * 0.25, h * 0.5, s, 0.77, false),
            Confirm = FindIcon(gray, "btn_white_confirm", w * 0.35, h * 0.55, w * 0.65, h * 0.45, s, 0.83, false),
            BaitCards = MapFishingVision.GetBaitCenters(gray),
            Reel = exit is null ? null : MapFishingVision.ShouldHold(frame)
        };
    }

    /// <summary>使用原版鱼类模型识别鱼群和鱼饵落点。</summary>
    private object FindFish(Mat frame)
    {
        _fish ??= new MapFishingVision(_fishModelPath);
        return _fish.Recognize(frame);
    }

    /// <summary>返回匹配图标中心的归一化位置，供 macOS 将截图映射到窗口坐标。</summary>
    private UiPoint? FindIcon(Mat frame, string name, double x, double y, double width, double height,
        double scale, double threshold, bool masked)
    {
        var region = new Rect((int)x, (int)y, (int)width, (int)height) & new Rect(0, 0, frame.Width, frame.Height);
        var template = GetUiTemplate(name);
        if (template.Empty())
            return null;

        using var resized = new Mat();
        Cv2.Resize(template, resized, default, scale, scale, InterpolationFlags.Area);
        if (region.Width < resized.Width || region.Height < resized.Height)
            return null;
        using var search = new Mat(frame, region);
        using var mask = new Mat();
        if (masked)
            Cv2.Threshold(resized, mask, 1, 255, ThresholdTypes.Binary);
        var method = masked ? TemplateMatchModes.CCorrNormed : TemplateMatchModes.CCoeffNormed;
        var (point, value) = TemplateMatchHelper.MatchTemplate(search, resized, method, masked ? mask : null);
        if (!double.IsFinite(value) || value < threshold)
            return null;
        return new UiPoint((region.X + point.X + resized.Width / 2d) / frame.Width,
            (region.Y + point.Y + resized.Height / 2d) / frame.Height);
    }

    /// <summary>在同一识别进程内复用原版灰度模板。</summary>
    private Mat GetUiTemplate(string name)
    {
        if (!_uiTemplates.TryGetValue(name, out var template))
        {
            template = Cv2.ImRead(Path.Combine(_uiDirectory, name + ".png"), ImreadModes.Grayscale);
            _uiTemplates.Add(name, template);
        }
        return template;
    }

    /// <summary>打开当前地图的原版特征资源。</summary>
    private MapFeatureMatcher OpenFeatures(bool big)
    {
        var size = _scene == "Teyvat" ? (big ? 256 : 2048) : 1024;
        var prefix = Path.Combine(_root, $"{_scene}_0_{size}");
        var image = File.Exists(prefix + ".png") ? prefix + ".png" : null;
        return new MapFeatureMatcher(prefix, image);
    }

    /// <summary>用地图资源本身截取一块作为夹具，验证原生库与原版坐标能配合使用。</summary>
    public static void SelfTest(string mapAssetDirectory)
    {
        var prefix = Path.Combine(mapAssetDirectory, "Teyvat", "Teyvat_0_256");
        using var map = Cv2.ImRead(prefix + ".png", ImreadModes.Grayscale);
        using var features = new MapFeatureMatcher(prefix, prefix + ".png");
        var area = new Rect(4200, 2350, 400, 300);
        using var query = new Mat(map, area);
        using var transform = features.Match(query, null, new Point2f(4400, 2500), 0.9, 1.1)
            ?? throw new InvalidOperationException("原版地图特征校验未找到位置。");
        var result = MapFeatureMatcher.Project(transform, 200, 150);
        if (Math.Abs(result.X - 4400) > 2 || Math.Abs(result.Y - 2500) > 2)
            throw new InvalidOperationException($"原版地图特征坐标错误：{result}");
        Console.WriteLine("原版提瓦特地图 SIFT 特征与坐标校验通过。");
        using var globalTransform = features.Match(query, null, null, 0.9, 1.1)
            ?? throw new InvalidOperationException("原版地图全局定位校验未找到位置。");
        var global = MapFeatureMatcher.Project(globalTransform, 200, 150);
        if (Math.Abs(global.X - result.X) > 2 || Math.Abs(global.Y - result.Y) > 2)
            throw new InvalidOperationException("地图全局和局部识别结果不一致。");
        CheckLayerResources(mapAssetDirectory);
        var model = Path.Combine(mapAssetDirectory, "..", "MapModels", "bgi_fish.onnx");
        using var fishing = new MapFishingVision(model);
        using var blank = new Mat(850, 1280, MatType.CV_8UC3, Scalar.All(114));
        _ = fishing.Recognize(blank);
        Console.WriteLine("原版鱼类 ONNX 模型前向推理通过。");
    }

    /// <summary>用打包模板检查地图门控、直传和候选排序，覆盖原生及缩小的 16:10 帧。</summary>
    public static void QuickTeleportSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        foreach (var icon in QuickTeleportIcons)
        {
            if (worker.GetUiTemplate(icon).Empty())
                throw new InvalidOperationException($"缺少快速传送模板：{icon}");
        }

        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(96));
        Put("GoTeleport", 1464, 1112);
        Put("MapCloseButton", 1822, 22);
        if (worker.FindQuickTeleport(frame).InMap)
            throw new InvalidOperationException("地图外的传送按钮被误识别。");
        if (worker.FindUi(frame) is not { MapControl: null, Close: null, Teleport: null } || worker.FindMap(frame) is not null)
            throw new InvalidOperationException("路线传送将纯色背景或普通关闭按钮误识别为大地图。");

        Put("MapSettingsButton", 31, 1110);
        if (worker.FindUi(frame) is not { MapControl: not null, Close: not null, Teleport: not null })
            throw new InvalidOperationException("路线传送未能识别大地图设置及传送面板。");
        using var scaled = new Mat();
        foreach (var size in new[] { new Size(1600, 1000), new Size(2880, 1800) })
        {
            Cv2.Resize(frame, scaled, size, interpolation: InterpolationFlags.Linear);
            var button = worker.FindQuickTeleport(scaled);
            if (!button.InMap || button.Teleport is not { } point
                || Math.Abs(point.X * 1920 - 1484.5) > 3 || Math.Abs(point.Y * 1200 - 1133) > 3)
                throw new InvalidOperationException($"16:10 帧中的传送按钮位置异常：{size}");
        }

        using var playCoverFrame = new Mat(1080, 1728, MatType.CV_8UC3, Scalar.All(224));
        if (worker.FindUi(playCoverFrame).MapControl is not null)
            throw new InvalidOperationException("PlayCover 16:10 亮背景误触发路线传送。");

        frame.SetTo(Scalar.All(96));
        Put("MapScaleButton", 34, 502);
        if (worker.FindUi(frame).MapControl is null)
            throw new InvalidOperationException("没有设置按钮时未能通过原版缩放滑块确认大地图。");
        if (worker.FindUi(frame).AreaSelector is not null)
            throw new InvalidOperationException("没有区域图标的画面被错误识别。");
        var areaCenter = new Point(1842, 1138);
        // 灰环、四角亮星和独立红点构成一帧最小夹具，坐标检查不依赖用户截图。
        Cv2.Circle(frame, areaCenter, 27, Scalar.All(137), 2);
        Point[] star =
        [
            new(1842, 1109), new(1852, 1128), new(1871, 1138), new(1852, 1148),
            new(1842, 1167), new(1832, 1148), new(1813, 1138), new(1832, 1128)
        ];
        Cv2.FillPoly(frame, new[] { star }, Scalar.All(225));
        Cv2.Circle(frame, new Point(1883, 1111), 9, new Scalar(85, 70, 239), -1);
        foreach (var size in new[] { new Size(1920, 1200), new Size(1728, 1080), new Size(1440, 900) })
        {
            Cv2.Resize(frame, scaled, size, interpolation: InterpolationFlags.Area);
            if (worker.FindUi(scaled).AreaSelector is not { } area
                || Math.Abs(area.X * 1920 - areaCenter.X) > 3 || Math.Abs(area.Y * 1200 - areaCenter.Y) > 3)
                throw new InvalidOperationException($"地图区域图标没有定位到当前四角星中心：{size}");
        }
        using (var scaleButton = new Mat(frame, new Rect(27, 405, 80, 250)))
            scaleButton.SetTo(Scalar.All(96));
        if (worker.FindUi(frame).AreaSelector is not null)
            throw new InvalidOperationException("大地图之外的四角星误触发了区域入口。");
        // 用两种截图色彩下的像素验证玩家箭头，并确认离开大地图后拒绝相同形状。
        Point[] player = [new(944, 580), new(944, 617), new(979, 599)];
        foreach (var color in new[] { new Scalar(250, 219, 104), new Scalar(255, 231, 4) })
        {
            Put("MapScaleButton", 34, 502);
            Cv2.FillConvexPoly(frame, player, color);
            if (worker.FindPlayerMapMarkers(frame) is not [{ } marker]
                || Math.Abs(marker.X * 1920 - 956) > 3 || Math.Abs(marker.Y * 1200 - 599) > 3)
                throw new InvalidOperationException("已打开大地图却未正确识别玩家箭头。");
        }
        using (var scaleButton = new Mat(frame, new Rect(27, 405, 80, 250)))
            scaleButton.SetTo(Scalar.All(96));
        if (worker.FindPlayerMapMarkers(frame).Length != 0)
            throw new InvalidOperationException("大地图以外不应识别玩家箭头。");
        Put("MapScaleButton", 34, 502);
        Put("Domain", 1278, 360);
        Put("TeleportWaypoint", 1278, 280);
        var list = worker.FindQuickTeleport(frame);
        if (!list.InMap || list.Teleport is not null || list.Labels.Count != 2
            || Math.Abs(list.Labels[0].Y * 1200 - 272) > 3 || Math.Abs(list.Labels[1].Y * 1200 - 352) > 3)
            throw new InvalidOperationException("候选传送项的文字区域或顺序异常。");

        Put("MapCloseButton", 1822, 22);
        if (worker.FindQuickTeleport(frame).Labels.Count != 0)
            throw new InvalidOperationException("未选中点位时不应识别候选。");
        Console.WriteLine("快速传送地图门控、按钮坐标与候选排序校验通过。");

        // 按原版识别区域放置夹具，供缩放和候选排序检查共用。
        void Put(string name, int x, int y)
        {
            var template = worker.GetUiTemplate(name);
            using var target = new Mat(frame, new Rect(x, y, template.Width, template.Height));
            Cv2.CvtColor(template, target, ColorConversionCodes.GRAY2BGR);
        }
    }

    /// <summary>核验两种宽高比的运动提示以及原版单分类矿石模型。</summary>
    public static void RouteSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        foreach (var height in new[] { 1080, 1200 })
        {
            using var frame = new Mat(height, 1920, MatType.CV_8UC3, Scalar.All(96));
            if (worker.InspectRouteMotion(frame) is not { Flying: false, Climbing: false, Leaf: false })
                throw new InvalidOperationException("空白画面误识别为路线运动提示。");
            Put("key_space", 1600);
            if (worker.InspectRouteMotion(frame) is not { Flying: true, Climbing: false })
                throw new InvalidOperationException("路线飞行提示识别失败。");
            Put("key_x", 1690);
            if (worker.InspectRouteMotion(frame) is not { Flying: false, Climbing: true })
                throw new InvalidOperationException("路线攀爬提示识别失败。");
            foreach (var point in new Point[] { new(1500, 80), new(1508, 39), new(1500, 93), new(1500, 70) })
                frame.Set(height - point.Y, point.X, new Vec3b(255, 255, 255));
            if (!worker.InspectRouteMotion(frame).Leaf)
                throw new InvalidOperationException("四叶印交互提示识别失败。");

            void Put(string name, int x)
            {
                var template = worker.GetUiTemplate(name);
                if (template.Empty())
                    throw new FileNotFoundException($"路线运动模板缺失：{name}");
                using var target = new Mat(frame, new Rect(x, height - 50, template.Width, template.Height));
                Cv2.CvtColor(template, target, ColorConversionCodes.GRAY2BGR);
            }
        }
        using var blank = new Mat(600, 960, MatType.CV_8UC3, Scalar.All(96));
        if (worker.FindRouteOre(blank).Length != 0)
            throw new InvalidOperationException("空白画面误识别为矿石。");
        Console.WriteLine("路线飞行、攀爬、四叶印与矿石模型校验通过。");
    }

    /// <summary>覆盖菜单中的假血条、战斗画面和编队进度条的正负样本。</summary>
    public static void CombatSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        using var frame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(96));
        Cv2.Rectangle(frame, new Rect(918, 355, 80, 5), new Scalar(90, 90, 255), -1);
        if (worker.InspectCombat(frame) is not { Playable: false, Target: null, PartyLoading: false })
            throw new InvalidOperationException("非游戏画面中的红色条形误触发战斗。");
        var icon = worker.GetUiTemplate("paimon_menu");
        using var hud = new Mat(frame, new Rect(16, 20, icon.Width, icon.Height));
        Cv2.CvtColor(icon, hud, ColorConversionCodes.GRAY2BGR);
        if (worker.InspectCombat(frame) is not { Playable: true, Target: { } target } ||
            Math.Abs(target.X - 0.5) > 0.01)
            throw new InvalidOperationException("战斗画面中的血条坐标错误。");
        frame.Set(1145, 1819, new Vec3b(41, 227, 249));
        if (!worker.InspectCombat(frame).Swimming)
            throw new InvalidOperationException("16:10 战斗画面中的游泳鼠标图标识别失败。");
        var experience = worker.GetUiTemplate("experience_57");
        using var number = new Mat(frame, new Rect(282, 730, experience.Width, experience.Height));
        Cv2.CvtColor(experience, number, ColorConversionCodes.GRAY2BGR);
        if (worker.InspectCombat(frame).EliteExperience)
            throw new InvalidOperationException("只有数字模板时误识别为精英经验。");
        using var label = new Mat(frame, new Rect(134, 729, 3, 3));
        label.SetTo(new Scalar(229, 232, 178));
        if (!worker.InspectCombat(frame).EliteExperience)
            throw new InvalidOperationException("16:10 精英经验的模板或特征色识别失败。");
        using var reduced = new Mat();
        Cv2.Resize(frame, reduced, new Size(1440, 900), interpolation: InterpolationFlags.Area);
        if (!worker.InspectCombat(reduced).EliteExperience)
            throw new InvalidOperationException("缩放后的精英经验特征色位置错误。");
        Cv2.PutText(frame, "40295", new Point(820, 465), HersheyFonts.HersheySimplex, 1.1, new Scalar(0, 155, 255), 3);
        if (FindCombatDamage(frame) is not { } damage || damage.X is < 0.4 or > 0.55)
            throw new InvalidOperationException("元素伤害数字色块坐标错误。");
        frame.SetTo(Scalar.All(96));
        frame.Set(50, 768, new Vec3b(250, 250, 250));
        if (worker.InspectCombat(frame).PartyLoading)
            throw new InvalidOperationException("缺少黄色进度条仍报告编队加载。");
        frame.Set(50, 790, new Vec3b(44, 235, 255));
        if (worker.InspectCombat(frame) is not { Playable: false, PartyLoading: true })
            throw new InvalidOperationException("未识别到有效的编队加载进度条。");
        Console.WriteLine("战斗 HUD、敌方血条和编队进度条校验通过。");
        CombatConditionSession.SelfTest();
        CombatComboCatalog.SelfTest();
        CombatElementalSkillVision.SelfTest(ElementalSkillModelPath());
        CombatBurstVision.SelfTest(BurstModelPath());
        using var aimFrame = new Mat(1080, 1920, MatType.CV_8UC3, Scalar.All(0));
        if (InspectSandroneOverheat(aimFrame) || InspectSandroneOverheat(frame))
            throw new InvalidOperationException("均匀暗场被误识别为桑多涅红温。");
        Cv2.Rectangle(aimFrame, new Rect(1094, 516, 3, 5), new Scalar(255, 0, 255), -1);
        Cv2.Rectangle(aimFrame, new Rect(1104, 562, 7, 14), new Scalar(43, 0, 255), -1);
        using var tallFrame = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(0));
        using var content = new Mat(tallFrame, new Rect(0, 60, 1920, 1080));
        aimFrame.CopyTo(content);
        if (!InspectSandroneOverheat(aimFrame) || !InspectSandroneOverheat(tallFrame))
            throw new InvalidOperationException("桑多涅红温合成样本的 16:9 或 16:10 参考坐标错误。");
        using var blank = new Mat(800, 1280, MatType.CV_8UC3, Scalar.All(114));
        _ = worker.FindCombatWorld(blank);
        Console.WriteLine("原版世界 ONNX 模型前向推理通过。");
    }

    /// <summary>用原版蒙德底图回放不同角度和比例的小地图，验证绘制坐标及开关门控。</summary>
    public static void MapMaskSelfTest(string mapAssetDirectory, string uiDirectory)
    {
        using var worker = new MapRecognitionStream(mapAssetDirectory, uiDirectory, "Teyvat", "SIFT");
        using var city = Cv2.ImRead(Path.Combine(mapAssetDirectory, "Teyvat", "City_102_gray.webp"), ImreadModes.Grayscale);
        using var patch = new Mat(city, new Rect(city.Width / 2 - 106, city.Height / 2 - 106, 212, 212));
        using var frame = new Mat(1200, 1920, MatType.CV_8UC1, Scalar.All(96));
        using var output = new Mat(frame, GetMiniMapRect(frame));
        var icon = worker.GetUiTemplate("paimon_menu");
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);

        foreach (var (angle, zoom) in new[] { (0d, 1d), (37d, 0.85d), (90d, 1d) })
        {
            using var matrix = Cv2.GetRotationMatrix2D(new Point2f(106, 106), angle, zoom);
            Cv2.WarpAffine(patch, output, matrix, patch.Size(), InterpolationFlags.Linear);
            using var scaled = new Mat();
            Cv2.Resize(frame, scaled, new Size(1728, 1080), interpolation: InterpolationFlags.Area);
            using var color = scaled.CvtColor(ColorConversionCodes.GRAY2BGR);
            var mini = worker.FindMapMask(color, showMiniMap: true).Mini
                ?? throw new InvalidOperationException($"未定位旋转 {angle}° 的小地图。");
            var rotation = Math.Atan2(-mini.HalfWidth.Y, -mini.HalfWidth.X) * 180 / Math.PI;
            var radius = double.Hypot(mini.HalfWidth.X, mini.HalfWidth.Y);
            if (Math.Abs(mini.Center.X + 782) > 3 || Math.Abs(mini.Center.Y - 2276.5) > 3
                || Math.Abs(rotation - angle) > 4 || Math.Abs(radius - 106 / (3 * zoom)) > 3
                || Math.Abs(mini.Area.Width * scaled.Width - 191) > 0.01)
                throw new InvalidOperationException($"小地图投影与回放不一致：{mini}");
        }
        using var disabled = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(disabled, showMiniMap: false) is not { Mini: null, Status: MapMaskStatus.Disabled })
            throw new InvalidOperationException("小地图遮罩关闭时仍返回标点视口。");

        using var wideHeader = new Mat(frame, new Rect(160, 21, icon.Width, icon.Height));
        header.SetTo(Scalar.All(96));
        icon.CopyTo(wideHeader);
        using var movedMenu = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(movedMenu, showMiniMap: true).Status != MapMaskStatus.Located)
            throw new InvalidOperationException("派蒙图标移出窄搜索区后未重新定位。");
        wideHeader.SetTo(Scalar.All(96));
        icon.CopyTo(header);
        output.SetTo(Scalar.All(96));
        using var flatTerrain = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(flatTerrain, showMiniMap: true).Status != MapMaskStatus.TerrainNotFound)
            throw new InvalidOperationException("主界面缺少地形特征时没有报告定位失败。");
        header.SetTo(Scalar.All(96));
        using var noMenu = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(noMenu, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.MainHudNotFound })
            throw new InvalidOperationException("未检测到派蒙图标时没有报告主界面识别失败。");
        var close = worker.GetUiTemplate("page_close_white");
        using var closeRegion = new Mat(frame, new Rect(frame.Width - close.Width - 18, 22, close.Width, close.Height));
        close.CopyTo(closeRegion);
        using var otherPage = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (worker.FindMapMask(otherPage, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.OtherInterface })
            throw new InvalidOperationException("菜单页未报告退出小地图场景。");
        worker.CheckMiniMapBounds(patch, icon);
        worker.CheckMiniMapWithTitleBar(patch, icon);
        worker.CheckMiniMapTerrainRefinement();
        worker.CheckMiniMapTerrainTracking(icon);
        Console.WriteLine("小地图遮罩识别、旋转、比例、裁剪与开关门控校验通过。");
    }

    /// <summary>近邻特征丢失时，应从当前帧恢复位置并拒绝无纹理或已经失效的旧姿态。</summary>
    private void CheckMiniMapTerrainTracking(Mat icon)
    {
        using var ground = Cv2.ImRead(Path.Combine(_root, "MapBack_2_gray.webp"), ImreadModes.Grayscale);
        var region = new Rect(3739, 2689, 212, 212);
        var expected = new Point2d(2318 - region.X - 105.5, 5120 - region.Y - 105.5);
        using var patch = new Mat(ground, region);
        using var rotated = new Mat();
        Cv2.Rotate(patch, rotated, RotateFlags.Rotate90Clockwise);

        using var frame = new Mat(1200, 1920, MatType.CV_8UC1, Scalar.All(96));
        var rect = GetMiniMapRect(frame);
        using var terrain = new Mat(frame, rect);
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);
        foreach (var (sample, step) in new[] { (patch, new Point2d(-1, 0)), (rotated, new Point2d(0, 1)) })
        {
            // 模拟局部特征搜索未返回结果，但上次验证的地形及方向仍可复用。
            _lastPosition = new Point2f(90_000, 90_000);
            _lastMiniMapPose = new MiniMapPose(new Point2d(expected.X + 4, expected.Y - 3), step,
                rect, frame.Size(), patch.Width, Stopwatch.GetTimestamp());
            sample.CopyTo(terrain);
            using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
            var result = FindMapMask(color, showMiniMap: true);
            if (result is not { Status: MapMaskStatus.Tracked, Mini: { } mini }
                || double.Hypot(mini.Center.X - expected.X, mini.Center.Y - expected.Y) > 0.35
                || double.Hypot(mini.HalfWidth.X - 106 * step.X, mini.HalfWidth.Y - 106 * step.Y) > 0.01)
                throw new InvalidOperationException($"小地图漏识后的局部地形跟踪错误：{result}");
        }

        terrain.SetTo(Scalar.All(96));
        _lastPosition = new Point2f(90_000, 90_000);
        using var flat = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(flat, showMiniMap: true) is not { Mini: null, Status: MapMaskStatus.TerrainNotFound })
            throw new InvalidOperationException("无纹理画面继续绘制了旧小地图位置。");

        patch.CopyTo(terrain);
        using var mask = CreateMiniMapMask(patch.Size(), outerRadius: 86, innerRadius: 30);
        using var shifted = new Mat(ground, new Rect(region.X + 4, region.Y - 3, region.Width, region.Height));
        if (MapTemplateMatcher.TrackOverlayFrame(shifted, mask, patch) is not { } offset
            || double.Hypot(offset.X - 4, offset.Y + 3) > 0.25)
            throw new InvalidOperationException("使用上一张实机画面跟踪时，未还原当前地形位移。");
        using var largerCrop = new Mat(ground, new Rect(region.X + 2, region.Y - 3, 216, 216));
        using var resized = new Mat();
        Cv2.Resize(largerCrop, resized, patch.Size(), interpolation: InterpolationFlags.Linear);
        if (MapTemplateMatcher.TrackOverlayFrame(resized, mask, patch, 216d / 212, new Point2d(4, -1)) is not { } motion
            || double.Hypot(motion.X, motion.Y) > 0.25)
            throw new InvalidOperationException("圆边轻微缩放或偏移被误算成玩家位置变化。");

        var verifiedAt = Stopwatch.GetTimestamp() - 10 * Stopwatch.Frequency;
        StoreMiniMapViewport(new MiniMapPose(expected, new Point2d(-1, 0), rect, frame.Size(), patch.Width, verifiedAt), patch);
        using var mapFrame = new Mat(frame.Size(), MatType.CV_8UC1, Scalar.All(96));
        var mapButton = GetUiTemplate("MapSettingsButton");
        using var mapButtonRegion = new Mat(mapFrame, new Rect(25, mapFrame.Height - 90, mapButton.Width, mapButton.Height));
        mapButton.CopyTo(mapButtonRegion);
        using var map = mapFrame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(map, showMiniMap: true) is not { Status: MapMaskStatus.BigMap, Mini: null })
            throw new InvalidOperationException("进入大地图时没有暂停小地图遮罩。");
        mapButtonRegion.SetTo(Scalar.All(96));
        var closeButton = GetUiTemplate("page_close_white");
        using var closeRegion = new Mat(mapFrame, new Rect(mapFrame.Width - closeButton.Width - 18, 22, closeButton.Width, closeButton.Height));
        closeButton.CopyTo(closeRegion);
        using var closingMap = mapFrame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(closingMap, showMiniMap: true) is not { Status: MapMaskStatus.OtherInterface, Mini: null })
            throw new InvalidOperationException("退图动画只剩关闭按钮时，仍返回了地图遮罩。");

        // 即使已超出旧姿态有效期、近邻特征不可用，回到同一片地形也能首帧复核位置。
        _lastPosition = new Point2f(90_000, 90_000);
        shifted.CopyTo(terrain);
        using var returned = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        if (FindMapMask(returned, showMiniMap: true) is not { Status: MapMaskStatus.Tracked, Mini: { } restored }
            || double.Hypot(restored.Center.X - (expected.X - 4), restored.Center.Y - (expected.Y + 3)) > 0.35)
            throw new InvalidOperationException("关闭大地图后的第一帧未按当前地形恢复小地图位置。");
        terrain.SetTo(Scalar.All(96));
        if (TrackMiniMapPose(terrain, mask, rect, frame.Size()) is not null)
            throw new InvalidOperationException("背景换成无纹理画面后仍沿用了地图切换前的位置。");
        patch.CopyTo(terrain);
        ResetMiniMapTracking();
        if (TrackMiniMapPose(terrain, mask, rect, frame.Size()) is not null)
            throw new InvalidOperationException("离开主界面后仍尝试复用旧小地图位置。");
        Console.WriteLine("小地图漏识恢复、旋转跟踪、大地图返回首帧复核和无纹理拒绝校验通过。");
    }

    /// <summary>标题栏计入帧高后，小地图仍按包括标题栏的坐标绘制。</summary>
    private void CheckMiniMapWithTitleBar(Mat patch, Mat icon)
    {
        const int width = 1920;
        const int height = 1200;
        const int title = 54;
        foreach (var gray in new[] { 247, 38 })
        {
            using var frame = new Mat(height + title, width, MatType.CV_8UC1, Scalar.All(gray));
            using var game = new Mat(frame, new Rect(0, title, width, height));
            game.SetTo(Scalar.All(96));
            using var terrain = new Mat(game, GetMiniMapRect(game));
            patch.CopyTo(terrain);
            using var header = new Mat(game, new Rect(15, 21, icon.Width, icon.Height));
            icon.CopyTo(header);
            using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
            using var topCrop = new Mat(color, new Rect(0, 0, width, 400));
            if (LocateMiniMapRect(topCrop, frame.Height).Y != GetMiniMapRect(game).Y + title)
                throw new InvalidOperationException("原生路线裁图未按完整窗口尺寸扣除标题栏。");
            var result = FindMapMask(color, showMiniMap: true);
            var mini = result.Mini
                ?? throw new InvalidOperationException("带标题栏的窗口未定位小地图。");
            if (result.Content is not { } content
                || Math.Abs(content.Y * frame.Height - title) > 1
                || Math.Abs((content.Y + content.Height * mini.Area.Y) * frame.Height - (19 + title)) > 1
                || double.Hypot(mini.Center.X + 782, mini.Center.Y - 2276.5) > 3)
                throw new InvalidOperationException($"标题栏偏移没有计入小地图绘制坐标：{mini}");
        }
    }

    /// <summary>用偏移并缩小的圆形地形校验定位和绘制使用同一小地图范围。</summary>
    private void CheckMiniMapBounds(Mat patch, Mat icon)
    {
        const int width = 1920;
        const int height = 1200;
        const int radius = 88;
        var center = new Point(190, 143);
        var area = new Rect(center.X - radius, center.Y - radius, 2 * radius, 2 * radius);
        using var frame = new Mat(height, width, MatType.CV_8UC1, Scalar.All(42));
        if (MiniMapOverlayBounds.Locate(frame, GetMiniMapRect(frame)) != GetMiniMapRect(frame))
            throw new InvalidOperationException("没有圆周证据时未保留原版小地图范围。");

        using var minimap = new Mat(frame, area);
        using var terrain = new Mat();
        Cv2.Resize(patch, terrain, area.Size);
        using var circle = new Mat(area.Size, MatType.CV_8UC1, Scalar.Black);
        Cv2.Circle(circle, new Point(radius, radius), radius - 1, Scalar.White, -1, LineTypes.AntiAlias);
        terrain.CopyTo(minimap, circle);
        Cv2.Circle(frame, center, radius, Scalar.All(238), 2, LineTypes.AntiAlias);
        using var header = new Mat(frame, new Rect(15, 21, icon.Width, icon.Height));
        icon.CopyTo(header);

        using var color = frame.CvtColor(ColorConversionCodes.GRAY2BGR);
        var mini = FindMapMask(color, showMiniMap: true).Mini
            ?? throw new InvalidOperationException("偏移并缩放后未定位圆形小地图。");
        var x = (mini.Area.X + mini.Area.Width / 2) * width;
        var y = (mini.Area.Y + mini.Area.Height / 2) * height;
        if (double.Hypot(x - center.X, y - center.Y) > 3
            || Math.Abs(mini.Area.Width * width - area.Width) > 6
            || double.Hypot(mini.Center.X + 782, mini.Center.Y - 2276.5) > 3)
            throw new InvalidOperationException($"小地图识别范围与绘制范围不一致：{mini}");
        using var routeWorker = new MapRecognitionStream(Path.GetDirectoryName(_root)!, _uiDirectory, _scene, "SIFT");
        routeWorker._lastPosition = _lastPosition;
        var route = routeWorker.Locate(color, reset: false)
            ?? throw new InvalidOperationException("路线定位未能识别偏移并缩放的小地图。");
        if (double.Hypot(route.X + 782, route.Y - 2276.5) > 3)
            throw new InvalidOperationException($"路线定位没有按实际小地图圆心计算坐标：{route}");
        if (routeWorker.Locate(color, reset: false, localOnly: true) is not { } tracked
            || double.Hypot(tracked.X - route.X, tracked.Y - route.Y) > 3)
            throw new InvalidOperationException("行进时的局部定位未能复核上一个坐标。");
        routeWorker._lastPosition = new Point2f(90_000, 90_000);
        if (routeWorker.Locate(color, reset: false, localOnly: true) is not null)
            throw new InvalidOperationException("行进时的局部定位不应回退到全图搜索。");
        Console.WriteLine("小地图真实圆边、缩放和偏移校验通过。");
    }

    /// <summary>用世界坐标已知的野外地形检查亚像素校正、旋转方向和无纹理回退。</summary>
    private void CheckMiniMapTerrainRefinement()
    {
        using var ground = Cv2.ImRead(Path.Combine(_root, "MapBack_2_gray.webp"), ImreadModes.Grayscale);
        var region = new Rect(3739, 2689, 212, 212);
        // mapback_info.json 中 MapBack_2 的左上角为 (2318, 5120)，每像素一个世界单位。
        var expected = new Point2d(2318 - region.X - 105.5, 5120 - region.Y - 105.5);
        using var patch = new Mat(ground, region);
        using var rotated = new Mat();
        Cv2.Rotate(patch, rotated, RotateFlags.Rotate90Clockwise);
        using var mask = CreateMiniMapMask(patch.Size(), outerRadius: 86, innerRadius: 30);
        var matcher = _templateMatcher ??= new MapTemplateMatcher(_root);
        foreach (var (sample, step) in new[] { (patch, new Point2d(-1, 0)), (rotated, new Point2d(0, 1)) })
        {
            foreach (var (dx, dy) in new[] { (0.75, -1.25), (-1.3, 0.65) })
            {
                var seed = new Point2d(expected.X + dx, expected.Y + dy);
                var result = matcher.RefineOverlayCenter(sample, mask, seed, step);
                if (result.DistanceTo(expected) > 0.25)
                    throw new InvalidOperationException($"小地图地形校正偏离已知位置：期望 {expected}，得到 {result}。");
            }
        }
        using var flat = new Mat(patch.Size(), MatType.CV_8UC1, Scalar.All(96));
        if (matcher.RefineOverlayCenter(flat, mask, expected, new Point2d(-1, 0)) != expected)
            throw new InvalidOperationException("小地图无地形纹理时改变了原始定位。");

        using var coldMatcher = new MapTemplateMatcher(_root);
        var coldSeed = new Point2d(expected.X + 0.75, expected.Y - 1.25);
        var direction = new Point2d(-1, 0);
        if (coldMatcher.RefineOverlayCenter(patch, mask, coldSeed, direction, loadInBackground: true) != coldSeed)
            throw new InvalidOperationException("小地图首帧未先交付特征定位结果。");
        var deadline = Stopwatch.StartNew();
        var refined = coldSeed;
        while (refined == coldSeed && deadline.Elapsed < TimeSpan.FromSeconds(10))
        {
            Thread.Sleep(25);
            refined = coldMatcher.RefineOverlayCenter(patch, mask, coldSeed, direction, loadInBackground: true);
        }
        if (refined.DistanceTo(expected) > 0.25)
            throw new InvalidOperationException("后台底图加载后未恢复小地图精修。");
        Console.WriteLine("小地图地形后台加载、亚像素校正和低置信度回退校验通过。");
    }

    /// <summary>检查分层地图在坐标转换后能重新定位一次局部切片。</summary>
    private static void CheckLayerResources(string root)
    {
        var directory = Path.Combine(root, "Enkanomiya");
        var descriptor = Path.Combine(directory, "mapback_abyssalpalace_info.json");
        using var manifest = JsonDocument.Parse(File.ReadAllBytes(descriptor));
        var layer = manifest.RootElement[0];
        var name = layer.GetProperty("LayerId").GetString();
        var left = layer.GetProperty("Left").GetDouble();
        var top = layer.GetProperty("Top").GetDouble();
        var scale = layer.GetProperty("Scale").GetDouble();
        using var gray = Cv2.ImRead(Path.Combine(directory, name + "_gray.webp"), ImreadModes.Grayscale);
        using var color = Cv2.ImRead(Path.Combine(directory, name + "_color.webp"), ImreadModes.Color);
        using var map = new MapTemplateMatcher(directory);
        using var patch = new Mat();
        using var mask = new Mat(156, 156, MatType.CV_8UC1, Scalar.Black);
        Cv2.Circle(mask, new Point(78, 78), 68, Scalar.White, -1);
        for (var i = 1; i <= 4; i++)
        {
            var centerX = color.Width * i / 5;
            var centerY = color.Height / 2;
            var roi = new Rect(centerX - 26, centerY - 26, 52, 52);
            using var sample = new Mat(color, roi);
            Cv2.Resize(sample, patch, new Size(156, 156), interpolation: InterpolationFlags.Cubic);
            var expected = new Point2f((float)(left - centerX * 5 / scale), (float)(top - centerY * 5 / scale));
            var found = map.Match(patch, mask, expected);
            if (found is not { } position || position.DistanceTo(expected) > 10)
                continue;
            Console.WriteLine("原版渊下宫分层模板与坐标校验通过。");
            return;
        }
        throw new InvalidOperationException("分层地图模板校验未定位到资源切片。");
    }

    public void Dispose()
    {
        _miniMapReference?.Gray.Dispose();
        _miniFeatures?.Dispose();
        if (_undergroundFeatures is not null)
            foreach (var features in _undergroundFeatures)
                features.Dispose();
        _bigFeatures?.Dispose();
        _templateMatcher?.Dispose();
        _skillCooldown?.Dispose();
        _elementalSkillVision?.Dispose();
        _burstVision?.Dispose();
        _preprocessor.Dispose();
        _fish?.Dispose();
        _combatWorld?.Dispose();
        _routeOre?.Dispose();
        foreach (var template in _uiTemplates.Values)
            template.Dispose();
    }

    /// <summary>当前小地图圆心对应的路线坐标及镜头朝向。</summary>
    private sealed record RoutePosition(float X, float Y, float Heading, float Confidence);

    /// <summary>一帧内识别到的传送界面控件。</summary>
    private sealed record MapUi(UiPoint? MapControl, UiPoint? Close, UiPoint? Teleport, UiPoint? Choose, UiPoint? Waypoint,
        UiPoint? Ground, UiPoint? AreaSelector = null);

    /// <summary>快速传送的一帧识别结果，候选区域仍需确认名称。</summary>
    private sealed record QuickTeleportUi(bool InMap, UiPoint? Teleport, IReadOnlyList<UiRegion> Labels);

    /// <summary>按有效截图尺寸归一化的候选名称区域。</summary>
    private sealed record UiRegion(double X, double Y, double Width, double Height);

    /// <summary>当前画面命中的大地图或小地图视口。</summary>
    private sealed record MapMaskUi(object? Map, MiniMaskViewport? Mini, MapMaskStatus Status, UiRegion? Content = null);

    /// <summary>分别报告界面判断与地形匹配的结果。</summary>
    [JsonConverter(typeof(JsonStringEnumConverter<MapMaskStatus>))]
    private enum MapMaskStatus { Disabled, BigMap, OtherInterface, MainHudNotFound, TerrainNotFound, Located, Tracked }

    /// <summary>小地图绘制所需的世界坐标中心、向右半径和归一化截图区域。</summary>
    private sealed record MiniMaskViewport(UiPoint Center, UiPoint HalfWidth, UiRegion Area, bool Tracked);

    /// <summary>带裁剪边界和 SIFT 最近校验时间的小地图投影。</summary>
    private sealed record MiniMapPose(Point2d Center, Point2d Step, Rect Area, Size FrameSize, int SampleSize, long VerifiedAt);

    /// <summary>图标的截图归一化坐标。</summary>
    private sealed record UiPoint(double X, double Y);
}
