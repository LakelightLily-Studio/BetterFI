using System.Buffers;
using BetterGenshinImpact.Core.Recognition.OCR;
using BetterGenshinImpact.Core.Recognition.OCR.Engine;
using BetterGenshinImpact.Core.Recognition.OCR.Paddle;
using BetterGenshinImpact.GameTask.AutoPick;
using Microsoft.ML.OnnxRuntime;
using OpenCvSharp;
using YamlDotNet.RepresentationModel;

namespace BetterFI.Mac.Recognition;

/// <summary>复用原版 PP-OCRv6 单行识别，模型在拾取进程启动时异步预热。</summary>
internal sealed class PickItemOcr(string directory) : IDisposable
{
    /// <summary>模型就绪前继续允许 Swift 使用系统 OCR。</summary>
    private readonly Task<Rec?> _model = Task.Run(() => Load(directory));
    /// <summary>相同名称区像素复用上一帧结果，避免提示停留时重复推理。</summary>
    private byte[]? _lastPixels;
    private OcrRecognizerResult? _lastResult;

    /// <summary>识别已分离的单行文字。调用方可为不能重取的画面短暂等待预热。</summary>
    public OcrRecognizerResult? RecognizeLine(Mat line, TimeSpan initialWait = default)
    {
        if (!_model.IsCompleted && initialWait > TimeSpan.Zero)
            _model.Wait(initialWait);
        return _model.IsCompletedSuccessfully ? _model.Result?.Run(line) : null;
    }

    /// <summary>读取 Swift 传入的 BGRA 名称区域，再按原版方法截取连续文字。</summary>
    public OcrRecognizerResult? Read(Stream input, int width, int height)
    {
        if (width is < 3 or > 4096 || height is < 3 or > 512)
            throw new ArgumentException("拾取文字区域尺寸超出允许范围。");

        var length = checked(width * height * 4);
        var pixels = ArrayPool<byte>.Shared.Rent(length);
        try
        {
            input.ReadExactly(pixels.AsSpan(0, length));
            if (!_model.IsCompletedSuccessfully || _model.Result is null)
                return null;

            using var bgra = Mat.FromPixelData(height, width, MatType.CV_8UC4, pixels);
            using var color = bgra.CvtColor(ColorConversionCodes.BGRA2BGR);
            var bounds = TextRectExtractor.GetTextBoundingRect(color);
            if (bounds.X >= 20 || bounds.Width <= 5 || bounds.Height <= 5)
                return null;

            using var line = new Mat(color, new Rect(0, 0, Math.Min(bounds.Right + 5, width), height));
            return RecognizeLine(line);
        }
        catch (Exception error) when (error is OnnxRuntimeException or OpenCVException)
        {
            Console.Error.WriteLine(error.Message);
            return null;
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(pixels);
        }
    }

    /// <summary>识别已经裁剪好的灰度名称区域，并在相同像素时复用结果。</summary>
    public OcrRecognizerResult? ReadGray(Mat image)
    {
        using var contiguous = new Mat();
        image.CopyTo(contiguous);
        contiguous.GetArray(out byte[] pixels);
        if (!_model.IsCompletedSuccessfully || _model.Result is null)
        {
            _lastPixels = null;
            _lastResult = null;
            return null;
        }

        if (_lastPixels is not null && pixels.AsSpan().SequenceEqual(_lastPixels))
            return _lastResult;
        _lastPixels = pixels;

        try
        {
            var bounds = TextRectExtractor.GetTextBoundingRect(image);
            if (bounds.X >= 20 || bounds.Width <= 5 || bounds.Height <= 5)
            {
                _lastResult = null;
                return null;
            }

            using var line = new Mat(image, new Rect(0, 0,
                Math.Min(bounds.Right + 5, image.Width), image.Height));
            using var color = new Mat();
            Cv2.CvtColor(line, color, ColorConversionCodes.GRAY2BGR);
            _lastResult = RecognizeLine(color);
            return _lastResult;
        }
        catch (Exception error) when (error is OnnxRuntimeException or OpenCVException)
        {
            Console.Error.WriteLine(error.Message);
            _lastResult = null;
            return null;
        }
    }

    /// <summary>从原版资源包加载模型与标签，限制线程数以免持续争用游戏线程。</summary>
    private static Rec? Load(string directory)
    {
        Rec? model = null;
        try
        {
            using var config = File.OpenText(Path.Combine(directory, "inference.yml"));
            var yaml = new YamlStream();
            yaml.Load(config);
            var labels = ((YamlSequenceNode)yaml.Documents[0].RootNode["PostProcess"]["character_dict"])
                .Select(node => ((YamlScalarNode)node).Value ?? "")
                .ToArray();
            using var options = new SessionOptions { IntraOpNumThreads = 2, InterOpNumThreads = 1 };
            options.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
            var session = new OrtOcrInferenceSession(new InferenceSession(Path.Combine(directory, "slim.onnx"), options));
            model = new Rec(labels, OcrVersionConfig.PpOcrV6, session);
            using var blank = new Mat(48, 120, MatType.CV_8UC3, Scalar.Black);
            model.Run(blank);
            return model;
        }
        catch (Exception error)
        {
            model?.Dispose();
            Console.Error.WriteLine(error.Message);
            return null;
        }
    }

    /// <summary>关闭进程前按顺序释放 Paddle 会话和 ONNX Runtime 环境。</summary>
    public void Dispose()
    {
        if (_model.GetAwaiter().GetResult() is not { } model)
            return;
        model.Dispose();
        OrtEnv.Instance().Dispose();
    }
}
