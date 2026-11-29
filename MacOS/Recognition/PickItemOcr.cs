using System.Buffers;
using BetterGenshinImpact.Core.Recognition.OCR;
using BetterGenshinImpact.Core.Recognition.OCR.Engine;
using BetterGenshinImpact.Core.Recognition.OCR.Paddle;
using BetterGenshinImpact.GameTask.AutoPick;
using Microsoft.ML.OnnxRuntime;
using OpenCvSharp;
using YamlDotNet.RepresentationModel;

namespace BetterFI.Mac.Recognition;

/// <summary>与 macOS 区域识别请求的高四位对应，零值沿用自动切换。</summary>
internal enum PickOcrEngine { Automatic = 0, Yap = 1, Paddle = 2 }

/// <summary>复用原版 Yap 和 PP-OCRv6，模型在拾取进程启动时异步预热。</summary>
internal sealed class PickItemOcr(string directory) : IDisposable
{
    /// <summary>模型就绪前继续允许 Swift 使用系统 OCR。</summary>
    private readonly Task<Rec?> _model = Task.Run(() => Load(directory));
    /// <summary>拾取专用模型先识别已知名称，其余画面交给 Paddle。</summary>
    private readonly Task<PickYapOcr?> _yap = Task.Run(() => PickYapOcr.Load(Path.Combine(directory, "Yap")));
    /// <summary>实际送入 OCR 的文字行像素相同时复用结果，避免右方背景变化触发重复推理。</summary>
    private byte[]? _lastPixels;
    private int _lastWidth;
    private OcrRecognizerResult? _lastResult;
    /// <summary>用于选择缓存所覆盖的区域并记录实际识别引擎。</summary>
    private string _lastEngine = "";
    /// <summary>缓存只复用于同一识别方式。</summary>
    private PickOcrEngine _lastMode;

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
    public (OcrRecognizerResult? Name, string Engine, bool? HasVisibleText) ReadGray(Mat image, PickOcrEngine mode)
    {
        var yap = mode != PickOcrEngine.Paddle && _yap.IsCompletedSuccessfully ? _yap.Result : null;
        var canUsePaddle = mode != PickOcrEngine.Yap && _model.IsCompletedSuccessfully && _model.Result is not null;
        if (yap is null && !canUsePaddle)
            return (null, "", null);

        try
        {
            var bounds = TextRectExtractor.GetTextBoundingRect(image);
            if (bounds.X >= 20 || bounds.Width <= 5 || bounds.Height <= 5)
                return (null, "", false);

            using var line = new Mat(image, new Rect(0, 0,
                Math.Min(bounds.Right + 5, image.Width), image.Height));
            var cachedInput = _lastEngine == "Yap" ? image : line;
            var pixels = CopyPixels(cachedInput);
            if (_lastMode == mode && _lastWidth == cachedInput.Width && _lastPixels is not null && pixels.AsSpan().SequenceEqual(_lastPixels))
                return (_lastResult, _lastEngine, true);

            var quick = TryYap(yap, image);
            var result = quick ?? (canUsePaddle ? RecognizeLine(line) : null);
            if (result is null)
                return (null, "", true);

            var actualInput = quick is null ? line : image;
            _lastResult = result;
            _lastWidth = actualInput.Width;
            _lastPixels = ReferenceEquals(cachedInput, actualInput) ? pixels : CopyPixels(actualInput);
            _lastEngine = quick is null ? "Paddle" : "Yap";
            _lastMode = mode;
            return (_lastResult, _lastEngine, true);
        }
        catch (Exception error) when (error is OnnxRuntimeException or OpenCVException)
        {
            Console.Error.WriteLine(error.Message);
            return (null, "", null);
        }
    }

    /// <summary>加速模型运行失败时继续尝试 Paddle，不使拾取流程中断。</summary>
    private static OcrRecognizerResult? TryYap(PickYapOcr? yap, Mat image)
    {
        try { return yap?.Recognize(image); }
        catch (Exception error) when (error is OnnxRuntimeException or OpenCVException)
        {
            Console.Error.WriteLine(error.Message);
            return null;
        }
    }

    /// <summary>将 ROI 的有效字节连续保存，用于下一帧的等值比较。</summary>
    private static byte[] CopyPixels(Mat image)
    {
        using var contiguous = image.Clone();
        contiguous.GetArray(out byte[] pixels);
        return pixels;
    }

    /// <summary>从原版资源包加载模型与标签，推理线程并行处理单行文字，空闲时停止自旋。</summary>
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
            using var options = new SessionOptions { IntraOpNumThreads = Math.Min(4, Environment.ProcessorCount), InterOpNumThreads = 1 };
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

    /// <summary>关闭进程前释放两套会话，再释放 ONNX Runtime 环境。</summary>
    public void Dispose()
    {
        var paddle = _model.GetAwaiter().GetResult();
        var yap = _yap.GetAwaiter().GetResult();
        paddle?.Dispose();
        yap?.Dispose();
        if (paddle is not null || yap is not null)
            OrtEnv.Instance().Dispose();
    }
}
