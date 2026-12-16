using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>复用原版战技图标分类模型，输出画面中角色、编号和冷却状态。</summary>
internal sealed class CombatElementalSkillVision(string modelPath) : IDisposable
{
    /// <summary>仅在自动连招第一次检查出战角色时载入模型。</summary>
    private CombatIconClassifier? _classifier;

    /// <summary>在原版右下角战技区域分类，附上从左上角起算的归一化边界。</summary>
    public Detection? Inspect(Mat frame, int slot)
    {
        var area = IconRect(frame.Size());
        if (area.Width < 16 || area.Height < 16)
            return null;
        using var icon = new Mat(frame, area);
        _classifier ??= new CombatIconClassifier(modelPath);
        var (label, confidence) = _classifier.Classify(icon);
        return Decode(label, confidence) is { } match
            ? new Detection(slot, match.Avatar, match.Code, match.Cooldown,
                new Region(area.X / (double)frame.Width, area.Y / (double)frame.Height,
                    area.Width / (double)frame.Width, area.Height / (double)frame.Height))
            : null;
    }

    /// <summary>保留原版 1080p 右下角偏移，适配按宽度缩小的截图。</summary>
    private static Rect IconRect(Size frame)
    {
        var scale = Math.Min(frame.Width / 1920d, 1d);
        var side = (int)Math.Round(82 * scale);
        return new Rect(frame.Width - (int)Math.Round(262 * scale), frame.Height - (int)Math.Round(130 * scale), side, side)
            & new Rect(0, 0, frame.Width, frame.Height);
    }

    /// <summary>模型包使用下划线分隔，原版分类工具也可返回以空格分隔的名称。</summary>
    private static (string Avatar, string Code, bool Cooldown)? Decode(string label, float confidence)
    {
        if (confidence <= 0.7f || !float.IsFinite(confidence))
            return null;
        var parts = label.Split(['_', ' '], StringSplitOptions.RemoveEmptyEntries);
        if (parts is not ["S", var avatar, var code, var state])
            return null;
        return state switch
        {
            "nocd" => (avatar, code, false),
            "cd" => (avatar, code, true),
            _ => null
        };
    }

    /// <summary>从实际模型包走一次前向推理，并验证类别语义与两种宽度的裁切。</summary>
    public static void SelfTest(string modelPath)
    {
        if (Decode("S_Xiangling_01_nocd", 0.99f) is not ("Xiangling", "01", false) ||
            Decode("S Arlecchino 02 cd", 0.95f) is not ("Arlecchino", "02", true) ||
            Decode("S_Xiangling_01_cd", 0.7f) is not null || Decode("A_01_nocd", 0.99f) is not null)
            throw new InvalidOperationException("战技图标的类别、编号或置信度校验失败。");
        if (IconRect(new Size(1920, 1200)) != new Rect(1658, 1070, 82, 82) ||
            IconRect(new Size(1440, 900)) != new Rect(1244, 802, 62, 62))
            throw new InvalidOperationException("战技图标裁切位置错误。");
        using var vision = new CombatElementalSkillVision(modelPath);
        using var blank = new Mat(1200, 1920, MatType.CV_8UC3, Scalar.All(27));
        _ = vision.Inspect(blank, 1);
        Console.WriteLine("原版战技图标 ONNX 前向推理、裁切及状态标签检查通过。");
    }

    /// <summary>释放战技分类模型。</summary>
    public void Dispose() => _classifier?.Dispose();

    /// <summary>槽位使用从 1 起算的可操控角色编号。</summary>
    public sealed record Detection(int Slot, string Avatar, string Code, bool Cooldown, Region Bounds);

    /// <summary>归一化的图标裁切区域。</summary>
    public sealed record Region(double X, double Y, double Width, double Height);
}
