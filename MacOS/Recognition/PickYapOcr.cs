using System.Text;
using System.Text.Json;
using BetterGenshinImpact.Core.Recognition.OCR;
using BetterGenshinImpact.Core.Recognition.OCR.Engine;
using BetterGenshinImpact.Core.Recognition.OCR.Paddle;
using Microsoft.ML.OnnxRuntime;
using OpenCvSharp;

namespace BetterFI.Mac.Recognition;

/// <summary>复用原版拾取专用模型，仅采纳训练词表中置信度足够的完整名称。</summary>
internal sealed class PickYapOcr(OrtOcrInferenceSession session, Dictionary<int, string> labels,
    HashSet<string> names) : IDisposable
{
    /// <summary>加载同版模型及字典，资源不可用时保留 Paddle 路径。</summary>
    public static PickYapOcr? Load(string directory)
    {
        PickYapOcr? model = null;
        try
        {
            var labels = JsonSerializer.Deserialize<Dictionary<int, string>>(
                File.ReadAllText(Path.Combine(directory, "index_2_word.json")));
            var names = JsonSerializer.Deserialize<HashSet<string>>(
                File.ReadAllText(Path.Combine(directory, "all_list.json")));
            if (labels is not { Count: > 0 } || names is not { Count: > 0 })
                return null;

            using var options = new SessionOptions { IntraOpNumThreads = 2, InterOpNumThreads = 1 };
            options.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
            var session = new OrtOcrInferenceSession(new InferenceSession(Path.Combine(directory, "model_training.onnx"), options));
            model = new PickYapOcr(session, labels, names);
            using var blank = new Mat(32, 304, MatType.CV_8UC1, Scalar.Black);
            model.Recognize(blank);
            return model;
        }
        catch (Exception error)
        {
            model?.Dispose();
            Console.Error.WriteLine(error.Message);
            return null;
        }
    }

    /// <summary>按原版 CTC 规则解码，任一字置信度偏低或名称不在词表时交给下一识别器。</summary>
    public OcrRecognizerResult? Recognize(Mat region)
    {
        using var input = region.Clone();
        var tensor = OcrUtils.ToTensorYapDnn(input, out var memory);
        using (memory)
        {
            var output = session.Run(tensor)[0];
            var rowLength = labels.Count;
            if (output.Shape is not [var rows, 1, var columns] || columns != rowLength || output.Data.Length != rows * columns)
                return null;

            var text = new StringBuilder();
            var previous = -1;
            var confidence = 1f;
            for (var row = 0; row < rows; row++)
            {
                var logits = output.Data.AsSpan(row * columns, columns);
                var best = 0;
                for (var index = 1; index < logits.Length; index++)
                    if (logits[index] > logits[best])
                        best = index;

                if (best != previous)
                {
                    if (!labels.TryGetValue(best, out var character))
                        return null;
                    if (character != "|")
                    {
                        var probability = MathF.Exp(logits[best]);
                        if (!float.IsFinite(probability) || probability < 0.975f)
                            return null;
                        text.Append(character);
                        confidence = Math.Min(confidence, probability);
                    }
                }
                previous = best;
            }

            var name = text.ToString();
            return names.Contains(name) ? new OcrRecognizerResult(name, confidence) : null;
        }
    }

    /// <summary>释放专用模型的推理会话。</summary>
    public void Dispose() => session.Dispose();
}
