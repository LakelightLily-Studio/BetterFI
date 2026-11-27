using System.Text.RegularExpressions;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;
using OpenCvSharp;
using OpenCvSharp.Dnn;

namespace BetterFI.Mac.Recognition;

/// <summary>在 macOS 上运行原版头像分类模型，直接使用模型附带的类别名称。</summary>
internal sealed class SkillCooldownAvatarClassifier : IDisposable
{
    /// <summary>当前识别进程的原版 ONNX 推理会话。</summary>
    private readonly InferenceSession _session;
    /// <summary>按模型输出顺序排列的角色类别。</summary>
    private readonly string[] _names;
    /// <summary>模型用于接收像素张量的节点名称。</summary>
    private readonly string _inputName;
    /// <summary>模型要求的 NCHW 形状。</summary>
    private readonly int[] _dimensions;

    /// <summary>使用 CPU 和固定线程数，将模型输入尺寸和分类顺序从模型本身读取。</summary>
    public SkillCooldownAvatarClassifier(string path)
    {
        using var options = new SessionOptions { IntraOpNumThreads = 2, InterOpNumThreads = 1 };
        options.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
        _session = new InferenceSession(path, options);
        try
        {
            (_inputName, var metadata) = _session.InputMetadata.Single();
            _dimensions = metadata.Dimensions;
            _names = Regex.Matches(_session.ModelMetadata.CustomMetadataMap["names"], @"(\d+):\s*'([^']+)'")
                .OrderBy(match => int.Parse(match.Groups[1].Value)).Select(match => match.Groups[2].Value).ToArray();
            if (metadata.ElementType != typeof(float) || _dimensions is not [1, 3, > 0, > 0] || _names.Length == 0)
                throw new InvalidDataException("头像分类模型的输入尺寸或类别不受支持。");
        }
        catch
        {
            _session.Dispose();
            throw;
        }
    }

    /// <summary>识别一张队伍头像，按原版的置信度门槛过滤并归并衣装类别。</summary>
    public string? Identify(Mat portrait)
    {
        using var blob = CvDnn.BlobFromImage(portrait, 1d / 255, new Size(_dimensions[3], _dimensions[2]),
            Scalar.Black, swapRB: true);
        using var pixels = blob.Reshape(1, 1);
        pixels.GetArray(out float[] data);
        using var output = _session.Run([NamedOnnxValue.CreateFromTensor(_inputName, new DenseTensor<float>(data, _dimensions))]);
        var scores = output.Single().AsTensor<float>().ToArray();
        if (scores.Length != _names.Length)
            throw new InvalidDataException("头像分类结果与原版类别数量不一致。");
        var index = Array.IndexOf(scores, scores.Max());
        var label = _names[index];
        var costume = label.IndexOf("Costume", StringComparison.Ordinal);
        var threshold = costume >= 0 || label.StartsWith("Qin", StringComparison.Ordinal) ? 0.51f : 0.7f;
        return scores[index] >= threshold ? (costume < 0 ? label : label[..costume]) : null;
    }

    /// <summary>释放原生推理会话。</summary>
    public void Dispose() => _session.Dispose();
}
